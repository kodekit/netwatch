#!/bin/bash
# Downloads the pinned third-party runtime assets and verifies their checksums.
# They are not committed; see docs/THIRD_PARTY.md for versions and licences.
set -euo pipefail
cd "$(dirname "$0")/.."

fetch() { # url  sha512(base64)  archive-path  destination
  local url=$1 expected=$2 member=$3 destination=$4 archive actual
  if [[ -f $destination ]]; then return; fi
  archive=$(mktemp)
  curl -fsSL --retry 3 -o "$archive" "$url"
  actual=$(openssl dgst -sha512 -binary "$archive" | openssl base64 -A)
  if [[ $actual != "$expected" ]]; then
    echo "Checksum mismatch for $url" >&2; rm -f "$archive"; exit 1
  fi
  mkdir -p "$(dirname "$destination")"
  tar -xzOf "$archive" "$member" > "$destination.part"
  mv "$destination.part" "$destination"
  rm -f "$archive"
  echo "Fetched $destination"
}

MAPLIBRE=https://registry.npmjs.org/maplibre-gl/-/maplibre-gl-5.24.2.tgz
MAPLIBRE_SHA='DDk/s+91kHQ7FTz967meLpVdb1+H0g8Sn6izPaT7Mlm2LUcOk+VqcMjiTxoMuWsnvTnrkcIEgDSx7hIVAcqWWQ=='
fetch "$MAPLIBRE" "$MAPLIBRE_SHA" package/dist/maplibre-gl.js  Resources/Map/vendor/maplibre-gl.js
fetch "$MAPLIBRE" "$MAPLIBRE_SHA" package/dist/maplibre-gl.css Resources/Map/vendor/maplibre-gl.css

GEOIP=https://registry.npmjs.org/@ip-location-db/geo-whois-asn-country-mmdb/-/geo-whois-asn-country-mmdb-2.3.2026061719.tgz
GEOIP_SHA='xemBDNQl4mCYDuVbqe3jKGKsVDykZGkfvebhtOh/3VGLadq8vsp7t7ontpMUt3hH7sAGT0eLDyJ99SV+0waxZg=='
fetch "$GEOIP" "$GEOIP_SHA" package/geo-whois-asn-country.mmdb Resources/Geo/country.mmdb
