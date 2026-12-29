# Third-party components

| Component | Version | Licence | Use |
|---|---|---|---|
| [MapLibre GL JS](https://github.com/maplibre/maplibre-gl-js) | 5.24.2 | BSD-3-Clause | Map rendering. Version 6 ships only as ES modules, which WebKit does not load from local files. |
| [geo-whois-asn-country](https://github.com/sapics/ip-location-db) | 2.3.2026061719 | CC0-1.0 | IP address to country |
| [Natural Earth](https://www.naturalearthdata.com) | 5.1.2 | Public domain | Country positions, offline map |
| [OpenFreeMap](https://openfreemap.org) | hosted | [Terms](https://openfreemap.org/tos/) | Map tiles, © OpenMapTiles, data from OpenStreetMap (ODbL) |

The first two are downloaded and checksum-verified by `scripts/fetch-assets.sh`. The map data files are regenerated with `scripts/generate-map-data.mjs`.

NetWatch contains no code, artwork or text from other firewall products.
