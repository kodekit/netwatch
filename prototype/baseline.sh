#!/bin/bash
# Temporary: memory of v0.2.0, and what the right column shows after a place is selected.
D=io.github.kodekit.netwatch; mkdir -p small
pkill -f com.apple.WebKit; defaults write $D preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"
sudo footprint -p $$ | head -5
run() { open -n dist/NetWatch.app --args -page "$1" -ApplePersistenceIgnoreState YES "${@:2}"; sleep "$W"; }
W=30 run Map; scripts/memory.sh "map open 30 s"; sleep 60; scripts/memory.sh "map open 90 s"
osascript -e 'tell application "System Events" to keystroke "w" using command down'; sleep 5; scripts/memory.sh "window closed 5 s"
sleep 40; scripts/memory.sh "window closed 45 s"; pkill -x NetWatch; sleep 2
W=15 run Connections; scripts/memory.sh "connections page"; pkill -x NetWatch; sleep 2
for page in Map Connections; do
  W=5 run $page -SampleData YES; screencapture -x small/$page-before.png; sleep 9; screencapture -x small/$page-after.png; pkill -x NetWatch; sleep 1
done
cd small; for f in *.png; do sips -s format jpeg --resampleWidth 1400 $f --out ${f%.png}.jpg >/dev/null; rm $f; done; cd ..
echo BEGIN-ARCHIVE; tar czf - small | base64 -b 4000; echo END-ARCHIVE
