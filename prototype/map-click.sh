#!/bin/bash
# The arm runner draws the map but does not show its canvas, so a copy of the canvas is laid over it for the pictures.
mkdir -p small; D=io.github.kodekit.netwatch
defaults write $D preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"
shot() { screencapture -x $1.png; sips -s format jpeg -s formatOptions 80 --resampleWidth 1600 $1.png --out small/$1.jpg >/dev/null; }
A=dist/NetWatch.app; H="$A/Contents/Helpers/NetWatch Dashboard.app"; M=$A/Contents/Resources/Map/map.js
echo "== unmodified app, live"
open $A --args -page Map -ApplePersistenceIgnoreState YES; sleep 30; shot live
scripts/memory.sh "map open 30 s"; pgrep -fl NetWatch
osascript -e 'tell application "System Events" to keystroke "w" using command down'; sleep 5; scripts/memory.sh "dashboard closed 5 s"; pgrep -fl NetWatch
sleep 25; scripts/memory.sh "dashboard closed 30 s"
pkill -x NetWatchDashboard; pkill -x NetWatch; sleep 1
echo "== clicks on routes"
cat >> $M <<'J'
setInterval(() => { const m = window.__m; if (!m) return; m.once("render", () => { const c = m.getCanvas();
  let i = document.getElementById("copy"); if (!i) { i = new Image(); i.id = "copy"; i.style.cssText = "position:absolute;inset:0;width:100%;height:100%;pointer-events:none"; c.after(i); }
  i.src = c.toDataURL(); }); m.triggerRepaint(); }, 1500);
J
sed -i '' 's/map = new maplibregl.Map/window.__m = map = new maplibregl.Map/; s/^  const report = (type, value) =>$/  const report = (type, value) => { if (type === "select") send("problem", "SELECT " + value); send(type, value); };\n  const send = (type, value) =>/' $M
grep -n "SELECT\|__m" $M | head
codesign --force --sign - "$H"; codesign --force --sign - $A
open -n "$H" --args -page Map -ApplePersistenceIgnoreState YES -SampleData YES; sleep 22; shot sample
for y in 420 432 444 456 468 480 492 504; do
  osascript -l JavaScript scripts/click.js 0 520 $y; sleep 1
  got=$(log show --last 3s --style compact --predicate "subsystem BEGINSWITH '$D'" | grep -o 'SELECT.*' | tail -1); echo "$y: $got"
  [[ $got == "SELECT "[A-Z][A-Z] ]] && [[ $got != *null* ]] && { sleep 3; shot "route-$y"; }
done
log show --last 2m --style compact --predicate "subsystem BEGINSWITH '$D'" | tail -20 | cut -c1-200
