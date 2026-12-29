#!/bin/bash
# Runs the built app on the CI Mac with real traffic, then with sample data, and captures each view.
# Fails if the app exits early or records no traffic.
set -euo pipefail
cd "$(dirname "$0")/.."
FAILED=0
OUT=screenshots; mkdir -p $OUT
DOMAIN=io.github.kodekit.netwatch
DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"

DASHBOARD="dist/NetWatch.app/Contents/Helpers/NetWatch Dashboard.app"

# Opens NetWatch the way a user does, which opens the dashboard. PID is the dashboard, AGENT the background app.
launch() { # page
  open dist/NetWatch.app --args -page "$1" -ApplePersistenceIgnoreState YES
  for _ in {1..40}; do AGENT=$(pgrep -x NetWatch) && PID=$(pgrep -x NetWatchDashboard) && return; sleep 0.5; done
  echo "NetWatch did not start" >&2; ps -ax | grep -i '[n]etwatch'; exit 1
}
# Sample data needs only the dashboard.
sample_view() { # page
  open -n "$DASHBOARD" --args -page "$1" -ApplePersistenceIgnoreState YES -SampleData YES
  for _ in {1..40}; do PID=$(pgrep -x NetWatchDashboard) && return; sleep 0.5; done
  echo "The dashboard did not start" >&2; exit 1
}
check() { # description, then a command that must succeed
  local what=$1; shift
  if "$@"; then echo "PASS: $what"; else echo "error: MISS: $what" >&2; FAILED=1; fi
}
capture() { # name  seconds to wait
  sleep "$2"
  kill -0 "$PID" || { echo "The dashboard exited early" >&2; exit 1; }
  screencapture -x "$OUT/$1.png"
}
quit() {
  pkill -x NetWatchDashboard || true; pkill -x NetWatch || true
  while pgrep -x 'NetWatch|NetWatchDashboard' >/dev/null; do sleep 0.2; done
}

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
check "the dashboard is in front" test "$(lsappinfo info -only pid "$(lsappinfo front)")" = "\"pid\"=$PID"
scripts/memory.sh "dashboard open, showing the map" | tee $OUT/resources.txt
# Processor time used over ten seconds.
cpu() { local a b; a=$(seconds "$1"); sleep 10; b=$(seconds "$1"); echo "$2: $(echo "($b - $a) * 10" | bc)% of one core" | tee -a $OUT/resources.txt; }
seconds() { ps -o time= -p "$1" | awk -F: '{print $1 * 60 + $2}'; }
cpu "$PID" "dashboard, map visible"
osascript -e 'tell application "System Events" to keystroke "w" using command down' || true
sleep 5
check "closing the window ends the dashboard" test -z "$(pgrep -x NetWatchDashboard)"
check "the background app keeps running" kill -0 "$AGENT"
scripts/memory.sh "dashboard closed" | tee -a $OUT/resources.txt
cpu "$AGENT" "background app, dashboard closed"
BEFORE=$(sqlite3 "$DB" 'SELECT COALESCE(SUM(bytes_in), 0) FROM traffic'); sleep 12
check "traffic is recorded while the dashboard is closed" test "$(sqlite3 "$DB" 'SELECT COALESCE(SUM(bytes_in), 0) FROM traffic')" -gt "$BEFORE"
open dist/NetWatch.app; sleep 6
check "opening NetWatch again shows the dashboard" pgrep -xq NetWatchDashboard
check "there is one background app" test "$(pgrep -x NetWatch)" = "$AGENT"
quit
launch Connections; capture 2-live-connections 12
# The rule switch: a click saves a rule, a second click removes it.
click() { perl -e 'alarm shift; exec @ARGV' 20 osascript -l JavaScript scripts/click.js 0 "$@"; }
rules() { sqlite3 "$DB" "SELECT COUNT(*) FROM rules"; }
for wanted in 1 0; do
  click 286 147 || true; sleep 2 # the switch of the first app
  if (( $(rules) == wanted )); then echo "PASS: rule switch leaves $wanted rule(s)"
  else echo "error: rule switch left $(rules) rules, wanted $wanted" >&2; FAILED=1; fi
  if (( wanted )); then capture 2-rule-switch 0; fi
done
# From monitoring only to the firewall: the mode menu, then Turn On, which must ask for the password.
click 66 -29 || true; capture 2-mode-menu 1
osascript -e 'tell application "System Events" to key code 53' || true
click 245 -24 || true; sleep 4; capture 2-turn-on 0
check "Turn On asks for the password" pgrep -f 'administrator privileges'
pkill -f 'administrator privileges' || true; capture 2-turn-on-cancelled 4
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
sample_view Map; capture 3-sample-map 14; quit
sample_view Rules; capture 4-sample-rules 6; quit
# Details of one connection: the first row, which is an incoming call.
sample_view Connections; sleep 6; click 300 81 || true; capture 4-connection-details 2; quit
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' || true
sample_view Map; capture 5-sample-map-dark 14; quit
log show --last 5m --style compact --info --debug --predicate "subsystem BEGINSWITH '$DOMAIN'" | tail -40 | tee $OUT/unified.log
exit $FAILED
