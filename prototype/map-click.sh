#!/bin/bash
# Does Gatekeeper stay quiet about the dashboard when the whole app was downloaded?
mkdir -p small; spctl --status
defaults write io.github.kodekit.netwatch preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"
shot() { screencapture -x $1.png; sips -s format jpeg -s formatOptions 80 --resampleWidth 1200 $1.png --out small/$1.jpg >/dev/null; }
A=$PWD/dist/NetWatch.app; H="$A/Contents/Helpers/NetWatch Dashboard.app"
xattr -r -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;$(uuidgen)" "$A"
echo "== opened directly, for comparison"
open "$H"; sleep 6; pgrep -fl NetWatchDashboard; shot direct; pkill -x NetWatchDashboard; pkill CoreServicesUIAgent; sleep 2
echo "== opened by the agent"
"$A/Contents/MacOS/NetWatch" -page Map & sleep 12
pgrep -fl NetWatchDashboard; lsappinfo info -only name,pid "$(lsappinfo front)"; shot by-agent
xattr -p com.apple.quarantine "$H"
