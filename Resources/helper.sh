#!/bin/sh
# Installs or removes the NetWatch firewall helper. Run as root:
#   helper.sh install /Applications/NetWatch.app
#   helper.sh remove
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
ID=io.github.kodekit.netwatch.helper
TOOL=/Library/PrivilegedHelperTools/$ID
SERVICE=/Library/LaunchDaemons/$ID.plist
DATA="/Library/Application Support/NetWatch"

[ "$(id -u)" = 0 ] || { echo "Run this with sudo" >&2; exit 1; }

stop() {
  launchctl bootout "system/$ID" 2>/dev/null || true
  # launchd finishes in the background.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    launchctl print "system/$ID" >/dev/null 2>&1 || break
    sleep 0.5
  done
  # The helper does this itself unless it was killed.
  pfctl -a com.apple/netwatch/openings -F all 2>/dev/null || true
  pfctl -a com.apple/netwatch -F all 2>/dev/null || true
}

case "${1:-}" in
install)
  APP=$2
  codesign --verify --strict "$APP"
  # Only this exact copy of the background app may control the helper.
  REQUIREMENT=$(codesign -d -r- "$APP/Contents/Helpers/NetWatch Agent.app" 2>/dev/null | sed -n 's/^#* *designated => //p')
  [ -n "$REQUIREMENT" ] || { echo "Could not read the app's signature" >&2; exit 1; }
  stop
  mkdir -p /Library/PrivilegedHelperTools "$DATA"
  # Up to version 0.3.1 the helper kept the rules here and enforced them without NetWatch.
  rm -f "$DATA/policy.json"
  chown root:wheel "$DATA"; chmod 755 "$DATA"
  install -o root -g wheel -m 755 "$APP/Contents/MacOS/NetWatchHelper" "$TOOL"
  xattr -c "$TOOL"
  printf '%s\n' "$REQUIREMENT" > "$DATA/client-requirement"
  chmod 644 "$DATA/client-requirement"
  # launchd starts the helper when NetWatch connects. It ends by itself when NetWatch quits. SuccessfulExit starts it
  # again after a crash, so that it can remove its packet filter rules; without a helper they would block everything.
  cat > "$SERVICE" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$ID</string>
	<key>Program</key><string>$TOOL</string>
	<key>MachServices</key><dict><key>$ID</key><true/></dict>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>ThrottleInterval</key><integer>3</integer>
	<key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
  chown root:wheel "$SERVICE"; chmod 644 "$SERVICE"
  launchctl enable "system/$ID"
  launchctl bootstrap system "$SERVICE"
  ;;
remove)
  stop
  rm -f "$TOOL" "$SERVICE" "$DATA/client-requirement" "$DATA/policy.json"
  rmdir "$DATA" 2>/dev/null || true
  ;;
*)
  echo "Usage: helper.sh install <NetWatch.app> | remove" >&2; exit 2
  ;;
esac
