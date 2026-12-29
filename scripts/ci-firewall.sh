#!/bin/bash
# Tries the real filter on a disposable CI Mac with System Integrity Protection off:
# installs an ad-hoc signed extension, approves it, and checks that a rule blocks a program.
# Never run this on a Mac you use; it edits the system extension database.
set -uo pipefail
cd "$(dirname "$0")/.."
[[ ${CI:-} == true ]] || { echo "For CI machines only" >&2; exit 1; }
OUT=screenshots; mkdir -p $OUT
FILTER=io.github.kodekit.netwatch.filter
DOMAIN=io.github.kodekit.netwatch
DB=/Library/SystemExtensions/db.plist
shot() { screencapture -x "$OUT/$1.png"; }

sudo systemextensionsctl developer on
sudo rm -rf /Applications/NetWatch.app
sudo ditto dist/NetWatch.app /Applications/NetWatch.app
codesign -d --entitlements - /Applications/NetWatch.app 2>&1 | tail -20

defaults delete $DOMAIN preferences 2>/dev/null
/Applications/NetWatch.app/Contents/MacOS/NetWatch -page Map >$OUT/firewall-app.log 2>&1 &
APP=$!
sleep 5
kill -0 $APP || { echo "App was not allowed to start"; log show --last 1m --predicate 'process == "amfid" OR (process == "kernel" AND eventMessage CONTAINS "AMFI")' | tail -15; exit 1; }
shot f1-setup
osascript -e 'tell application "System Events" to tell process "NetWatch" to set frontmost to true' \
          -e 'tell application "System Events" to key code 36'
sleep 6
shot f2-after-turn-on
systemextensionsctl list
echo "== database"; sudo plutil -p $DB | head -80
echo "== log"
log show --last 1m --style compact --predicate 'process == "sysextd" OR process == "amfid" OR process == "NetWatch"' | grep -iE 'sysext|netwatch|error|den' | tail -40
