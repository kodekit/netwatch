#!/bin/bash
# Runs the built app on the CI Mac with real traffic, then with sample data, and captures each view.
# Fails if the app exits early or records no traffic.
set -euo pipefail
cd "$(dirname "$0")/.."
FAILED=0
OUT=screenshots; mkdir -p $OUT
DOMAIN=io.github.kodekit.netwatch
DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"

launch() { # page  extra arguments…
  local page=$1; shift
  open -n dist/NetWatch.app --stdout "$PWD/$OUT/app.log" --stderr "$PWD/$OUT/app.log" \
    --args -page "$page" -ApplePersistenceIgnoreState YES "$@"
  for _ in {1..20}; do PID=$(pgrep -x NetWatch) && return; sleep 0.5; done
  echo "NetWatch did not start" >&2; exit 1
}
capture() { # name  seconds to wait
  sleep "$2"
  kill -0 "$PID" || { echo "NetWatch exited early" >&2; cat $OUT/app.log; exit 1; }
  screencapture -x "$OUT/$1.png"
}
quit() { kill "$PID"; while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done; }

# First run shows the setup sheet.
launch Map; capture 0-first-run 15; quit
defaults write $DOMAIN preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"

# Real traffic from this machine.
traffic() {
  while true; do
    for url in https://www.bbc.co.uk https://www.lemonde.fr https://www.jaist.ac.jp https://www.unimelb.edu.au \
               https://registro.br https://www.heise.de https://www.iitb.ac.in https://github.com; do
      curl -s -m 15 --limit-rate 40k -o /dev/null "$url" &
    done
    sleep 8
  done
}
traffic & TRAFFIC=$!
trap 'kill $TRAFFIC 2>/dev/null || true' EXIT
launch Map; capture 1-live-map 30
echo "== resources while showing the live map"
ps -axo pid,ppid,%cpu,rss,time,comm | grep -E 'NetWatch|nettop|WebContent|WebKit' | grep -v grep | tee $OUT/resources.txt
# Processor time used over ten seconds, window visible and then closed.
cpu() { local a b; a=$(seconds); sleep 10; b=$(seconds); echo "$1: $(echo "($b - $a) * 10" | bc)% of one core" | tee -a $OUT/resources.txt; }
seconds() { ps -o time= -p "$PID" | awk -F: '{print $1 * 60 + $2}'; }
cpu "NetWatch, map visible"
sample "$PID" 5 -file $OUT/sample.txt >/dev/null 2>&1 || true
osascript -e 'tell application "System Events" to keystroke "w" using command down' || true
sleep 3; cpu "NetWatch, window closed"
quit
launch Connections; capture 2-live-connections 12
# The rule switch: a click on Block saves a rule, a second click removes it.
click() { # x and y from the window's top left corner; a real mouse click
  perl -e 'alarm shift; exec @ARGV' 20 osascript -l JavaScript - "$1" "$2" <<'SCRIPT'
function run([x, y]) {
  ObjC.import("CoreGraphics");
  const [left, top] = Application("System Events").processes.byName("NetWatch").windows[0].position();
  const point = { x: left + Number(x), y: top + Number(y) };
  for (const type of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
    $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent($(), type, point, $.kCGMouseButtonLeft));
    delay(0.2);
  }
  return `clicked ${point.x}, ${point.y}`;
}
SCRIPT
}
rules() { sqlite3 "$DB" "SELECT COUNT(*) FROM rules"; }
for wanted in 1 0; do
  click 286 147 || true; sleep 2 # the block side of the first app
  if (( $(rules) == wanted )); then echo "PASS: rule switch leaves $wanted rule(s)"
  else echo "error: rule switch left $(rules) rules, wanted $wanted" >&2; FAILED=1; fi
  if (( wanted )); then capture 2-rule-switch 0; fi
done
perl -e 'alarm shift; exec @ARGV' 40 osascript -e 'tell application "System Events" to tell process "NetWatch" to get {role, description, name} of UI elements of UI element 1 of row 1 of outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1' || true
quit
kill $TRAFFIC 2>/dev/null || true

EVENTS=$(sqlite3 "$DB" 'SELECT COUNT(*) FROM events')
BYTES=$(sqlite3 "$DB" 'SELECT COALESCE(SUM(bytes_in), 0) FROM traffic')
echo "Recorded $EVENTS events and $BYTES bytes received"
if (( EVENTS == 0 || BYTES == 0 )); then
  echo "error: no traffic was recorded" >&2
  FAILED=1
fi

# Sample data, which shows states the runner cannot produce.
launch Map -SampleData YES; capture 3-sample-map 14; quit
launch Rules -SampleData YES; capture 4-sample-rules 6; quit
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' || true
launch Map -SampleData YES; capture 5-sample-map-dark 14; quit
log show --last 3m --style compact --info --debug --predicate "subsystem == '$DOMAIN'" | tail -40 | tee $OUT/unified.log
exit $FAILED
