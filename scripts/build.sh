#!/bin/bash
# Builds dist/NetWatch.app for Intel.
#
#   scripts/build.sh                                            for your own Mac, no Apple account needed
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build.sh   signed for giving to others
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY=${SIGN_IDENTITY:--}
VERSION=$(<VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)

./scripts/fetch-assets.sh
swift build -c release --arch x86_64
BIN=$(swift build -c release --arch x86_64 --show-bin-path)

APP=dist/NetWatch.app
DASHBOARD="$APP/Contents/Helpers/NetWatch Dashboard.app"
rm -rf dist; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$DASHBOARD/Contents/MacOS"
cp "$BIN/NetWatch" "$BIN/NetWatchHelper" "$APP/Contents/MacOS/"
cp "$BIN/NetWatchDashboard" "$DASHBOARD/Contents/MacOS/"
cp -R Resources/Map Resources/Geo Resources/helper.sh "$APP/Contents/Resources/"
info() { sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILD/g" "$1" > "$2/Contents/Info.plist"; }
info Config/App-Info.plist "$APP"
info Config/Dashboard-Info.plist "$DASHBOARD"

SIGN=(codesign --force --sign "$IDENTITY" --options runtime)
[[ $IDENTITY != - ]] && SIGN+=(--timestamp)
"${SIGN[@]}" --identifier io.github.kodekit.netwatch.helper "$APP/Contents/MacOS/NetWatchHelper"
# Inner programs first: the app's signature covers theirs.
"${SIGN[@]}" "$DASHBOARD"
"${SIGN[@]}" "$APP"

codesign --verify --strict --deep "$APP"
echo "Built $APP $VERSION ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
