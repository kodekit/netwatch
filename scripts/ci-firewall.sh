#!/bin/bash
# Installs the real helper on a disposable CI Mac and checks allow, block and ask on live connections.
# Never run this on a Mac you use: it replaces NetWatch's rules and installs test programs.
set -uo pipefail
cd "$(dirname "$0")/.."
[[ ${CI:-} == true ]] || { echo "For CI machines only" >&2; exit 1; }
OUT=$PWD/screenshots; mkdir -p "$OUT"
DOMAIN=io.github.kodekit.netwatch
DB="$HOME/Library/Application Support/NetWatch/netwatch.sqlite"
T=$(mktemp -d); T=$(cd "$T" && pwd -P)
APP=/Applications/NetWatch.app
FAILED=0

limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
pass() { echo "PASS: $1"; }
miss() { echo "MISS: $1"; FAILED=1; }
# expect <description> <pattern> <command…>: the command's output must match
expect() {
  local what=$1 want=$2 got; shift 2
  if [[ $(type -t "$1") == function ]]; then got=$("$@"); else got=$(limit 30 "$@" 2>&1 | tr '\n' ' '); fi
  if [[ $got =~ $want ]]; then pass "$what ($got)"; else miss "$what (wanted $want, got $got)"; fi
}
preferences() { defaults write $DOMAIN preferences -data "$(printf '%s' "$1" | xxd -p | tr -d '\n')"; }
rule() { # app key or "", action, destination JSON
  local id app="" destination=${3:-}; id=$(uuidgen)
  [[ -n $destination ]] || destination='{"any":{}}'
  [[ -n $1 ]] && app="\"appKey\":\"$1\",\"appName\":\"${1##*/}\","
  sqlite3 "$DB" "INSERT INTO rules VALUES ('$id', CAST('{\"id\":\"$id\",$app\"destination\":$destination,\"action\":\"$2\",\"lifetime\":\"always\",\"isEnabled\":true,\"createdAt\":0}' AS BLOB))"
}
start() { open $APP --args -page "$1" -ApplePersistenceIgnoreState YES; sleep "$2"; }
quit() { # Ends both programs without warning, like a crash.
  pkill -x NetWatch; pkill -x NetWatchAgent; while pgrep -qx "NetWatch|NetWatchAgent"; do sleep 0.2; done
}
# What Quit NetWatch in the menu bar does, asked over the dashboard's socket.
quit_properly() {
  python3 - "$HOME/Library/Application Support/NetWatch/agent.socket" <<'PY'
import socket, struct, sys
agent = socket.socket(socket.AF_UNIX); agent.connect(sys.argv[1])
message = b'{"quit":{}}'; agent.sendall(struct.pack(">I", len(message)) + message); agent.recv(4)
PY
  pkill -x NetWatch; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -qx NetWatchAgent || return 0; sleep 0.5; done; return 1
}
helper() { pgrep -qf "^/Library/PrivilegedHelperTools/$DOMAIN.helper" && echo running || echo stopped; }
network_is_open() { # after <what>
  expect "blocked app connects after $1" ^connected "$T/blockme" tcp 1.1.1.1 443
  expect "app without a rule connects after $1" ^connected "$T/newcomer" tcp 1.1.1.1 443
  expect "no packet filter rules after $1" ^$ sudo sh -c 'pfctl -a com.apple/netwatch -s rules 2>/dev/null'
  expect "helper after $1" ^stopped helper_later
}
helper_later() { sleep 7; helper; }
answer() { # Allow or Block, in the question panel
  limit 15 osascript -l JavaScript scripts/click.js 3 $([[ $1 == Allow ]] && echo -47 || echo -113) -29
}

for name in allowme blockme askme newcomer stayer listener; do clang -Wno-everything -o "$T/$name" Tests/Firewall/client.c || exit 1; done
swiftc -o "$T/modern" Tests/Firewall/modern.swift && cp "$T/modern" "$T/modernblock" || exit 1
ditto dist/NetWatch.app $APP
sudo python3 Tests/Firewall/peer.py 7001 > "$T/peer.log" 2>&1 &
sleep 2

echo "== learn what this machine itself needs"
preferences '{"hasCompletedSetup":true}'; start Connections 12; quit
sqlite3 "$DB" "SELECT DISTINCT app FROM events" | grep -v "^apple/" | while read -r key; do rule "$key" allow; done
for name in allowme stayer modern; do rule "path:$T/$name" allow; done
for name in blockme modernblock listener; do rule "path:$T/$name" block; done
rule "" block '{"domain":{"_0":"example.org"}}'
rule "" block '{"domain":{"_0":"local-dns.example"}}'

echo "== before"
for name in blockme askme; do expect "$name connects" ^connected "$T/$name" tcp 1.1.1.1 443; done
expect "IPv6 works" ^connected "$T/blockme" tcp fd66::2 80
expect "modern connects" ^connected "$T/modernblock" tcp 1.1.1.1 443
speed() { /usr/bin/curl -s -o /dev/null -m 15 -w "$1: %{speed_download} B/s, connect %{time_connect} s\n" "https://speed.cloudflare.com/__down?bytes=80000000"; }
speed "without the firewall"
( "$T/listener" listen 7001 ) > "$T/listen-before.log"; expect "incoming call accepted" ^accepted cat "$T/listen-before.log"

echo "== install"
# As left behind by version 0.3, whose helper enforced this file without NetWatch.
sudo mkdir -p "/Library/Application Support/NetWatch"
echo '{"mode":"firewall","isPaused":false,"defaultAction":"ask","allowsAppleSoftware":true,"rules":[]}' | sudo tee "/Library/Application Support/NetWatch/policy.json" >/dev/null
sudo $APP/Contents/Resources/helper.sh install $APP || exit 1
(sleep 660; sudo $APP/Contents/Resources/helper.sh remove) & # Never leave the machine cut off.
sudo cat "/Library/Application Support/NetWatch/client-requirement"
expect "nothing is blocked before NetWatch connects" ^connected "$T/newcomer" tcp 1.1.1.1 443
expect "helper without NetWatch" ^stopped helper_later
# Settings of version 0.3.1, whose default was to allow.
preferences '{"version":2,"hasCompletedSetup":true,"mode":"firewall","defaultAction":"allow"}'
(while sleep 0.5; do date +%T; netstat -anv -p tcp | grep -v LISTEN; done > "$T/sockets.log") & SOCKETS=$!
start Connections 6
pgrep -fl NetWatchHelper\|netwatch.helper; sudo pfctl -a com.apple/netwatch -s rules 2>/dev/null

echo "== enforce"
expect "allowed TCP" ^connected "$T/allowme" tcp 1.1.1.1 443
expect "blocked TCP" refused "$T/blockme" tcp 1.1.1.1 443
expect "allowed UDP" ^answered "$T/allowme" udp 1.1.1.1 53
expect "blocked UDP" refused "$T/blockme" udp 1.1.1.1 53
expect "allowed IPv6 TCP" ^connected "$T/allowme" tcp fd66::2 80
# Refusals travel through this Mac's own address, which must be on an ordinary interface. Nobody answers at fd88::2.
LAN=$(route -n get default | awk '/interface/{print $2}')
sudo ifconfig "$LAN" inet6 fd88::1 prefixlen 64 alias; sleep 3
# As root, because Local Network privacy keeps other command line tools from a neighbouring address.
expect "blocked IPv6 TCP" refused sudo "$T/blockme" tcp fd88::2 80
expect "allowed IPv6 UDP" ^answered "$T/allowme" udp fd66::2 53
expect "blocked IPv6 UDP" refused sudo "$T/blockme" udp fd88::2 53
expect "allowed Network.framework" ^connected "$T/modern" tcp 1.1.1.1 443
expect "blocked Network.framework" refused "$T/modernblock" tcp 1.1.1.1 443
expect "allowed QUIC" ^connected "$T/modern" quic cloudflare-quic.com 443
expect "blocked QUIC" 'refused|no answer' "$T/modernblock" quic cloudflare-quic.com 443
for service in 4 72 128 184 224; do expect "type of service $service does not get past" refused "$T/blockme" tcp 1.1.1.1 443 $service; done
expect "blocked domain" ^000 /usr/bin/curl -s -m 8 -o /dev/null -w '%{http_code}' https://example.org
expect "other domains" ^200 /usr/bin/curl -s -m 8 -o /dev/null -w '%{http_code}' https://www.apple.com
for port in 7001 7002; do # IPv4, IPv6
  "$T/listener" listen $port > "$T/listen-$port.log" & LISTENER=$!
  sleep 4; kill $LISTENER
  if grep -q accepted "$T/listen-$port.log"; then miss "blocked incoming connection on $port"; else pass "blocked incoming connection on $port"; fi
  expect "allowed incoming connection on $port" ^accepted "$T/allowme" listen $port
done
speed "with the firewall"

echo "== the question, after an update from version 0.3.1"
# First answer what the machine itself asked, so that the next question is ours.
for _ in {1..12}; do [[ $(answer Allow) == clicked* ]] || break; sleep 1; done
for choice in Allow Block; do
  [[ $choice == Block ]] && { cp "$T/askme" "$T/askme2"; NAME=askme2; WANT=refused; } || { NAME=askme; WANT=^connected; }
  "$T/$NAME" tcp 1.1.1.1 443 > "$T/$NAME.log" 2>&1 &
  sleep 3; limit 10 screencapture -x "$OUT/7-ask-$choice.png"
  [[ -s "$T/$NAME.log" ]] && miss "$NAME is held" || pass "$NAME is held"
  answer $choice; sleep 2
  expect "$NAME after $choice" $WANT cat "$T/$NAME.log"
  expect "$NAME again, from the saved rule" $WANT "$T/$NAME" tcp 1.1.1.1 443
done
"$T/newcomer" tcp 1.1.1.1 443 > "$T/unanswered.log" 2>&1 & sleep 49
expect "blocked without an answer" refused cat "$T/unanswered.log"

echo "== the window is closed"
osascript -l JavaScript scripts/click.js 0 21 21; sleep 3
if pgrep -qx NetWatch; then miss "the window closes"; else pass "the window closes"; fi
expect "helper with the window closed" ^running helper
expect "still blocked with the window closed" refused "$T/blockme" tcp 1.1.1.1 443
"$T/newcomer" tcp 1.1.1.1 443 > "$T/held.log" 2>&1 & sleep 3
[[ -s "$T/held.log" ]] && miss "still asks with the window closed" || pass "still asks with the window closed"

echo "== Quit NetWatch"
quit_properly && pass "NetWatch quits" || miss "NetWatch quits"
sleep 1; expect "a held connection is let go" ^connected cat "$T/held.log"
network_is_open "Quit"
start Connections 6
expect "helper after opening NetWatch again, without a password" ^running helper
expect "blocked again" refused "$T/blockme" tcp 1.1.1.1 443
limit 10 screencapture -x "$OUT/8-firewall-active.png"

echo "== NetWatch crashes"
pkill -9 -x NetWatchAgent; pkill -9 -x NetWatch; sleep 1; network_is_open "a crash of NetWatch"
start Connections 6; expect "blocked after the crash" refused "$T/blockme" tcp 1.1.1.1 443
echo "== the helper crashes"
sudo pkill -9 -f netwatch.helper; sleep 8
expect "blocked after the helper crashed" refused "$T/blockme" tcp 1.1.1.1 443
expect "allowed after the helper crashed" ^connected "$T/allowme" tcp 1.1.1.1 443
echo "== both crash"
sudo pkill -9 -f netwatch.helper; quit; sleep 6; network_is_open "a crash of both"
echo "== the service is loaded again, as when the Mac starts"
sudo launchctl bootout system/$DOMAIN.helper; sleep 2
sudo launchctl bootstrap system /Library/LaunchDaemons/$DOMAIN.helper.plist; network_is_open "a restart"
start Connections 6; expect "blocked after the restart" refused "$T/blockme" tcp 1.1.1.1 443

echo "== a program that updates itself"
# A different file at the same path.
clang -Wno-everything -O2 -DUPDATED=1 -o "$T/new" Tests/Firewall/client.c
cmp -s "$T/new" "$T/blockme" && miss "the update is a different file"
for name in blockme allowme; do cp "$T/new" "$T/$name.new"; mv -f "$T/$name.new" "$T/$name"; done
expect "still blocked after its update" refused "$T/blockme" tcp 1.1.1.1 443
expect "still allowed after its update" ^connected "$T/allowme" tcp 1.1.1.1 443

echo "== a DNS service on this Mac"
sudo python3 Tests/Firewall/dns.py & sleep 2
expect "address without a known name" ^connected "$T/allowme" tcp 1.0.0.1 443
expect "local DNS answers" ^1.0.0.1 dig +short +time=3 @127.0.0.1 www.local-dns.example
sleep 1; expect "domain rule from a local DNS answer" refused "$T/allowme" tcp 1.0.0.1 443
expect "local DNS stays reachable" ^1.0.0.1 dig +short +time=3 @127.0.0.1 other.example
sudo pkill -f Tests/Firewall/dns.py

echo "== a helper that was stopped by hand"
sudo launchctl bootout system/$DOMAIN.helper; sleep 2
expect "nothing is blocked without the helper" ^connected "$T/blockme" tcp 1.1.1.1 443
start Connections 6; limit 10 screencapture -x "$OUT/6-helper-stopped.png"
limit 15 osascript -l JavaScript scripts/click.js 0 289 -29; sleep 4
if pgrep -f 'administrator privileges' >/dev/null; then pass "Update asks for the password"; else miss "Update asks for the password"; fi
pkill -f 'administrator privileges'; quit
sudo $APP/Contents/Resources/helper.sh install $APP; start Connections 6
expect "blocked again after the update" refused "$T/blockme" tcp 1.1.1.1 443
expect "allowed after the update" ^connected "$T/allowme" tcp 1.1.1.1 443
sqlite3 "$DB" "SELECT app, decision, json_extract(CAST(body AS TEXT),'\$.reason') FROM events WHERE app LIKE 'path:$T%' ORDER BY first_seen DESC LIMIT 14" | sed "s|$T/||"

kill $SOCKETS
echo "== undecided connections, and programs listed under a bare name"
sqlite3 "$DB" "SELECT decision, json_extract(CAST(body AS TEXT),'\$.reason'), count(*) FROM events GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 12"
sqlite3 "$DB" "SELECT DISTINCT app FROM events WHERE app LIKE 'name:%'"
echo "== connections nobody owned"
sqlite3 "$DB" "SELECT json_extract(CAST(body AS TEXT),'\$.localPort'), CAST(body AS TEXT) FROM events WHERE app='unknown' LIMIT 6" | cut -c1-420 | while IFS='|' read -r port body; do
  echo "$body"; grep "\.$port " "$T/sockets.log" | sort | uniq -c | head -3 | cut -c1-220
done

echo "== a new block rule ends open connections"
"$T/stayer" stay 1.1.1.1 80 > "$T/stay.log" 2>&1 &
sleep 2; quit; sqlite3 "$DB" "DELETE FROM rules WHERE CAST(body AS TEXT) LIKE '%/stayer%'"; rule "path:$T/stayer" block
start Map 6; expect "open connection was cut" 'connected (Connection reset|Broken pipe|Connection refused)' cat "$T/stay.log"

echo "== changing the mode in the window"
main() { limit 15 osascript -l JavaScript scripts/click.js 0 "$@"; sleep 3; }
main 289 -29; expect "Pause lets everything through" ^connected "$T/blockme" tcp 1.1.1.1 443
limit 10 screencapture -x "$OUT/9-paused.png"
main 289 -29; expect "Resume blocks again" refused "$T/blockme" tcp 1.1.1.1 443
main 75 -36; limit 10 screencapture -x "$OUT/9-mode-menu.png"
main 97 798; expect "Monitor Only, chosen in the menu, blocks nothing" ^connected "$T/blockme" tcp 1.1.1.1 443
expect "helper in Monitor Only" ^stopped helper_later
main 289 -29; expect "Turn On, with the helper installed, blocks again" refused "$T/blockme" tcp 1.1.1.1 443

ps -axo time,rss,comm | grep '[n]etwatch.helper'

echo "== log"
limit 30 log show --last 8m --style compact --predicate "subsystem BEGINSWITH '$DOMAIN'" | tail -25 | cut -c1-250
sort "$T/peer.log" | uniq -c | sort -rn | head

echo "== crashes"
CRASHES=$(sudo find ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports -name '*etwatch*.ips' -o -name 'NetWatch*.ips' 2>/dev/null)
if [[ -z $CRASHES ]]; then pass "nothing crashed"; else miss "nothing crashed"; fi
while read -r report; do
  [[ -n $report ]] && sudo cat "$report" | python3 -c '
import json, sys
sys.stdin.readline()
report = json.load(sys.stdin)
print(report["procName"], report["captureTime"], report["exception"].get("type"), report.get("asi"))
thread = next(thread for thread in report["threads"] if thread.get("triggered"))
print("queue", thread.get("queue"))
for frame in thread["frames"][:14]: print("  ", report["usedImages"][frame["imageIndex"]].get("name"), frame.get("symbol"))'
done <<< "$CRASHES"

echo "== remove"
sudo $APP/Contents/Resources/helper.sh remove
expect "rules are gone" ^$ sudo sh -c 'pfctl -a com.apple/netwatch -s rules 2>/dev/null; ls /Library/PrivilegedHelperTools | grep netwatch'
expect "connections are normal again" ^connected "$T/blockme" tcp 1.1.1.1 443
exit $FAILED
