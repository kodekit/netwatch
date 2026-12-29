#!/bin/bash
# Tries the real filter on a disposable CI Mac with System Integrity Protection off: installs an ad-hoc
# signed extension, approves it, and checks that a rule blocks one connection and not another.
# Never run this on a Mac you use; it adds an administrator account.
set -uo pipefail
cd "$(dirname "$0")/.."
[[ ${CI:-} == true ]] || { echo "For CI machines only" >&2; exit 1; }
OUT=screenshots; mkdir -p $OUT
FILTER=io.github.kodekit.netwatch.filter
DOMAIN=io.github.kodekit.netwatch
EXTENSIONS=/Library/SystemExtensions/db.plist
HISTORY="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"
BREW_CURL=$(brew --prefix)/opt/curl/bin/curl
FAILED=0

# Some of these tools wait for a login prompt that nobody will answer.
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
shot() { limit 10 screencapture -x "$OUT/$1.png"; }
press() { # button name, process
  limit 10 osascript -e "tell application \"System Events\" to tell process \"$2\" to click (first button of window 1 whose name is \"$1\")"
}
preferences() { defaults write $DOMAIN preferences -data "$(printf '%s' "$1" | xxd -p | tr -d '\n')"; }
rule() { # app key, action, extra JSON
  local id; id=$(uuidgen)
  sqlite3 "$HISTORY" "INSERT INTO rules VALUES ('$id', CAST('{\"id\":\"$id\",\"appKey\":\"$1\",\"appName\":\"${1##*/}\",\"destination\":{\"any\":{}},\"action\":\"$2\",\"lifetime\":\"always\",\"isEnabled\":true,\"createdAt\":0$3}' AS BLOB))"
}
start() { open /Applications/NetWatch.app --args -page "$1" -ApplePersistenceIgnoreState YES; sleep "$2"; }
quit() { pkill -x NetWatch; sleep 2; }
expect() { # description, wanted exit state (ok or fail), command…
  local what=$1 wanted=$2 got=ok; shift 2
  "$@" >/dev/null 2>&1 || got=fail
  if [[ $got == "$wanted" ]]; then echo "PASS: $what"; else echo "MISS: $what (wanted $wanted, got $got)"; FAILED=1; fi
}
web() { curl -s -m 8 -o /dev/null "$1"; }

sudo ditto dist/NetWatch.app /Applications/NetWatch.app

echo "== learn which programs this machine itself needs"
preferences '{"hasCompletedSetup":true}'
start Map 15; quit
sqlite3 "$HISTORY" "SELECT DISTINCT app FROM events" | grep -v curl | while read -r key; do rule "$key" allow ""; done
rule apple/com.apple.curl block ',"port":443'
expect "curl reaches port 443 before the filter" ok web https://www.apple.com

echo "== install"
SETUP='{"mode":"firewall","defaultAction":"ask","hasCompletedSetup":false}'
preferences "$SETUP"; start Map 8
limit 10 osascript -e 'tell application "System Events" to key code 36'
sleep 5; shot f1-approval
limit 10 systemextensionsctl list
# Approve it the way a person does, with a temporary administrator made for this disposable machine.
ADMIN=netwatchtest PASSWORD=$(uuidgen)
limit 30 sudo sysadminctl -addUser $ADMIN -password "$PASSWORD" -admin 2>&1 | tail -2
pkill -x "System Settings"
open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?extensionPointIdentifier=com.apple.system_extension.network_extension.extension-point"
for _ in {1..20}; do
  [[ $(limit 5 osascript -e 'tell application "System Events" to count windows of process "System Settings"') -gt 0 ]] && break; sleep 2
done
sleep 6; shot f1-settings
limit 60 osascript <<'SCRIPT'
tell application "System Events" to tell process "System Settings"
  repeat with e in (entire contents of window 1)
    try
      set r to role of e
      if r is "AXCheckBox" then
        log "switch " & (description of e) & " " & (value of e)
        if value of e is 0 then click e
        return "switched on"
      else if r is "AXButton" or r is "AXStaticText" then
        log r & " " & (description of e) & " " & (value of e)
      end if
    end try
  end repeat
  return "no switch found"
end tell
SCRIPT
sleep 5; shot f1-password
ADMIN=$ADMIN PASSWORD=$PASSWORD limit 30 osascript <<'SCRIPT'
tell application "System Events"
  repeat with p in (every process whose name is in {"SecurityAgent", "coreautha", "System Settings", "LocalAuthenticationRemoteService"})
    repeat with w in windows of p
      set f to (every text field of w)
      log (name of p) & ": " & (count f) & " fields"
      if (count f) is 2 then
        set value of item 1 of f to (system attribute "ADMIN")
        set value of item 2 of f to (system attribute "PASSWORD")
        key code 36
        return "answered"
      end if
    end repeat
  end repeat
  return "no password prompt found"
end tell
SCRIPT
sleep 6; shot f1-switched
sudo plutil -extract extensions.0.state raw $EXTENSIONS
pkill -x "System Settings"
quit; preferences "$SETUP"; start Map 8
limit 10 osascript -e 'tell application "System Events" to key code 36'
sleep 6; shot f2-filter-consent
# The consent dialog can belong to several system processes, so look for its button everywhere.
limit 30 osascript <<'SCRIPT'
tell application "System Events"
  repeat with p in (every process whose name is not "NetWatch")
    try
      repeat with w in windows of p
        repeat with b in (every button of w)
          log (name of p) & ": " & (name of b)
          if name of b is "Allow" then
            click b
            return "Allowed in " & name of p
          end if
        end repeat
      end repeat
    end try
  end repeat
  return "No consent dialog found"
end tell
SCRIPT
sleep 8; shot f3-running
pgrep -fl $FILTER

echo "== enforce"
expect "curl is blocked on port 443" fail web https://www.apple.com
expect "curl is allowed on port 80 (Apple software default)" ok web http://www.apple.com
"$BREW_CURL" -s -m 30 -o /dev/null https://example.com & ASKED=$!
sleep 4; shot f4-ask
press Allow NetWatch
expect "a held connection continues after Allow" ok wait $ASKED
sleep 3; shot f5-after-answer
sqlite3 "$HISTORY" "SELECT app, decision, json_extract(CAST(body AS TEXT),'\$.reason'), json_extract(CAST(body AS TEXT),'\$.remotePort'), json_extract(CAST(body AS TEXT),'\$.remoteHost'), json_extract(CAST(body AS TEXT),'\$.bytesIn') FROM events WHERE app LIKE '%curl%' ORDER BY first_seen DESC LIMIT 12"

echo "== log"
limit 40 log show --last 2m --style compact --predicate "subsystem BEGINSWITH '$DOMAIN' OR (process IN {'sysextd','nesessionmanager','amfid','neagent','launchd'} AND eventMessage CONTAINS 'netwatch')" | tail -45 | cut -c1-260
exit $FAILED
