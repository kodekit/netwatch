#!/bin/bash
# Builds dist/NetWatch.app for Intel.
#
#   scripts/build.sh                  monitor-only app, ad-hoc signed, runs on this Mac
#   SIGN_IDENTITY="Developer ID Application: …" TEAM_ID=ABCDE12345 \
#   APP_PROFILE=app.provisionprofile FILTER_PROFILE=filter.provisionprofile \
#     scripts/build.sh                app with the firewall extension
#
# Use an "Apple Development" identity with development profiles for local testing.
# WITH_FILTER=1 without an identity embeds an ad-hoc signed extension; macOS loads that
# only with System Integrity Protection off, so it is for disposable test machines.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY=${SIGN_IDENTITY:--}
TEAM=${TEAM_ID:-}
WITH_FILTER=${WITH_FILTER:-$([[ $IDENTITY != - ]] && echo 1 || echo 0)}
VERSION=$(<VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
# On macOS an app group, and any Mach service in it, starts with the team identifier.
GROUP=${TEAM:+$TEAM.}io.github.kodekit.netwatch
FILTER_ID=io.github.kodekit.netwatch.filter
FILTER_ENTITLEMENT=content-filter-provider
[[ $IDENTITY == "Developer ID"* ]] && FILTER_ENTITLEMENT=content-filter-provider-systemextension

if [[ $IDENTITY != - && ( -z $TEAM || -z ${APP_PROFILE:-} || -z ${FILTER_PROFILE:-} ) ]]; then
  echo "SIGN_IDENTITY also needs TEAM_ID, APP_PROFILE and FILTER_PROFILE" >&2; exit 1
fi

./scripts/fetch-assets.sh
swift build -c release --arch x86_64
BIN=$(swift build -c release --arch x86_64 --show-bin-path)

APP=dist/NetWatch.app
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
rm -rf dist; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

fill() { # template  destination
  sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILD/g" -e "s/@TEAM@/$TEAM/g" \
      -e "s/@GROUP@/$GROUP/g" -e "s/@FILTER_ENTITLEMENT@/$FILTER_ENTITLEMENT/g" "$1" > "$2"
}

SIGN=(codesign --force --sign "$IDENTITY" --options runtime)
[[ $IDENTITY != - ]] && SIGN+=(--timestamp)

cp "$BIN/NetWatch" "$APP/Contents/MacOS/"
cp -R Resources/Map Resources/Geo "$APP/Contents/Resources/"
fill Config/App-Info.plist "$APP/Contents/Info.plist"

if [[ $WITH_FILTER == 1 ]]; then
  EXTENSION=$APP/Contents/Library/SystemExtensions/$FILTER_ID.systemextension
  mkdir -p "$EXTENSION/Contents/MacOS"
  cp "$BIN/NetWatchFilter" "$EXTENSION/Contents/MacOS/$FILTER_ID"
  fill Config/Filter-Info.plist "$EXTENSION/Contents/Info.plist"
  fill Config/Filter.entitlements "$WORK/filter.entitlements"
  fill Config/App.entitlements "$WORK/app.entitlements"
  if [[ $IDENTITY != - ]]; then
    cp "$FILTER_PROFILE" "$EXTENSION/Contents/embedded.provisionprofile"
    cp "$APP_PROFILE" "$APP/Contents/embedded.provisionprofile"
  fi
  "${SIGN[@]}" --entitlements "$WORK/filter.entitlements" "$EXTENSION"
  "${SIGN[@]}" --entitlements "$WORK/app.entitlements" "$APP"
else
  "${SIGN[@]}" "$APP"
fi

codesign --verify --strict --deep "$APP"
echo "Built $APP $VERSION ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
