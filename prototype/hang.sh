#!/bin/bash
# Opens the connections page repeatedly under load and samples the dashboard when it stops answering clicks.
mkdir -p small; DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"
defaults write io.github.kodekit.netwatch preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"
(while true; do for u in https://www.bbc.co.uk https://www.lemonde.fr https://www.heise.de https://www.iitb.ac.in https://github.com https://www.jaist.ac.jp; do curl -s -m 15 --limit-rate 40k -o /dev/null $u & done; sleep 8; done) & T=$!
rules() { sqlite3 "$DB" "SELECT COUNT(*) FROM rules"; }
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
  open dist/NetWatch.app --args -page Connections -ApplePersistenceIgnoreState YES; sleep 13
  before=$(rules); perl -e 'alarm shift; exec @ARGV' 20 osascript -l JavaScript scripts/click.js 0 286 147; sleep 2
  P=$(pgrep -x NetWatch); echo "round $i: rules $before -> $(rules), cpu $(ps -o %cpu=,time= -p $P)"
  if [[ $before == $(rules) ]]; then
    sample $P 3 -file small/hang-$i.txt >/dev/null 2>&1; echo "== HANG $i"; sed -n '/Call graph/,/Thread_/p' small/hang-$i.txt | head -5
    grep -m1 -A70 'com.apple.main-thread' small/hang-$i.txt | cut -c1-190
    screencapture -x h.png; sips -s format jpeg --resampleWidth 1200 h.png --out small/h$i.jpg >/dev/null
  fi
  pkill -x NetWatch; pkill -x NetWatchAgent; sleep 2
done
kill $T

