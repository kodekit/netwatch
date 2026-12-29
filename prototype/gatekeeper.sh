#!/bin/bash
# Does Gatekeeper stay quiet about the dashboard when the whole app was downloaded?
mkdir -p small; spctl --status
defaults write io.github.kodekit.netwatch preferences -data "$(printf '{"hasCompletedSetup":true}' | xxd -p)"
A=$PWD/dist/NetWatch.app; H="$A/Contents/Helpers/NetWatch Dashboard.app"
xattr -r -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;$(uuidgen)" "$A"
"$A/Contents/MacOS/NetWatch" -page Map > /dev/null 2>&1 & sleep 15
pgrep -fl NetWatchDashboard; perl -e 'alarm shift; exec @ARGV' 5 lsappinfo info -only name,pid "$(lsappinfo front)"
xattr -p com.apple.quarantine "$H"; xattr -p com.apple.quarantine "$H/Contents/MacOS/NetWatchDashboard"
perl -e 'alarm shift; exec @ARGV' 10 screencapture -x g.png; sips -s format jpeg --resampleWidth 1200 g.png --out small/gatekeeper.jpg >/dev/null
pgrep -fl CoreServicesUIAgent; pkill -x NetWatchDashboard; pkill -x NetWatch; true
