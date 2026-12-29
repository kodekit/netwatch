#!/bin/bash
# Temporary: download speed with and without the filter, strictly alternating. CI only.
APP=/Applications/NetWatch.app; DOMAIN=io.github.kodekit.netwatch; S=$DOMAIN.helper
DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"
prefs() { defaults write $DOMAIN preferences -data "$(printf '%s' "$1" | xxd -p | tr -d '\n')"; }
quit() { pkill -x NetWatch; while pgrep -qx NetWatch; do sleep 0.2; done; }
get() { /usr/bin/curl -s -o /dev/null -m 15 -w "%{speed_download} %{time_connect}" "https://speed.cloudflare.com/__down?bytes=80000000"; }
ditto dist/NetWatch.app $APP
prefs '{"hasCompletedSetup":true,"mode":"firewall","defaultAction":"allow"}'
open $APP; sleep 5; quit
id=$(uuidgen); sqlite3 "$DB" "INSERT INTO rules VALUES ('$id', CAST('{\"id\":\"$id\",\"destination\":{\"domain\":{\"_0\":\"example.org\"}},\"action\":\"block\",\"lifetime\":\"always\",\"isEnabled\":true,\"createdAt\":0}' AS BLOB))"
sudo $APP/Contents/Resources/helper.sh install $APP; open $APP; sleep 7; quit
get > /dev/null
for round in 1 2 3 4 5 6 7 8 9 10 11 12; do
  n=$(sudo pfctl -a com.apple/netwatch -s rules 2>/dev/null | wc -l); echo "on  $(get) rules $n"
  sudo launchctl bootout system/$S; sleep 1
  n=$(sudo pfctl -a com.apple/netwatch -s rules 2>/dev/null | wc -l); echo "off $(get) rules $n"
  sudo launchctl bootstrap system /Library/LaunchDaemons/$S.plist; sleep 2
done
sudo $APP/Contents/Resources/helper.sh remove
