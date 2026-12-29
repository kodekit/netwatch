#!/bin/bash
# Temporary: download speed with and without the firewall, alternating to cancel out network noise. CI only.
APP=/Applications/NetWatch.app; DOMAIN=io.github.kodekit.netwatch
DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"
prefs() { defaults write $DOMAIN preferences -data "$(printf '%s' "$1" | xxd -p | tr -d '\n')"; }
quit() { pkill -x NetWatch; while pgrep -qx NetWatch; do sleep 0.2; done; }
get() { /usr/bin/curl -s -o /dev/null -m 15 -w "%{speed_download} " "https://speed.cloudflare.com/__down?bytes=90000000"; }
line() { printf "%-28s" "$1"; for _ in 1 2 3; do get; done; echo; }
ditto dist/NetWatch.app $APP
prefs '{"hasCompletedSetup":true,"mode":"firewall","defaultAction":"allow"}'
get > /dev/null
for round in 1 2 3; do
  line "off"
  open $APP --args -page Connections -ApplePersistenceIgnoreState YES; sleep 6
  line "app open, no firewall"
  sudo $APP/Contents/Resources/helper.sh install $APP; sleep 7
  sudo pfctl -a com.apple/netwatch -s rules 2>/dev/null | wc -l
  line "app open, firewall"
  quit; sleep 1; line "app closed, firewall"
  sudo pfctl -a com.apple/netwatch -F rules 2>/dev/null; line "pf enabled, no rules"
  sudo $APP/Contents/Resources/helper.sh remove; sleep 1
done
