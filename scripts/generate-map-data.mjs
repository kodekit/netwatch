#!/usr/bin/env node
// Regenerates the two committed map data files from Natural Earth (public domain).
//   countries.json   ISO code -> label point, used to place country-level endpoints
//   world.js        simplified outlines, used as the offline base map
// Usage: node scripts/generate-map-data.mjs
import { writeFile } from "node:fs/promises";

const base = "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v5.1.2/geojson";
const load = async (scale) => (await fetch(`${base}/ne_${scale}_admin_0_countries.geojson`)).json();
const round = (n, digits) => Number(n.toFixed(digits));
const roundRing = (ring) => ring.map(([x, y]) => [round(x, 1), round(y, 1)]);

const detailed = await load("50m");
const points = {};
for (const { properties: p } of detailed.features) {
  const code = p.ISO_A2_EH;
  if (!/^[A-Z]{2}$/.test(code)) continue;
  // Several territories can share one ISO code; keep the most prominent.
  if (points[code] && points[code].rank <= p.LABELRANK) continue;
  points[code] = { rank: p.LABELRANK, at: [round(p.LABEL_X, 2), round(p.LABEL_Y, 2)] };
}
const countries = Object.fromEntries(
  Object.keys(points).sort().map((code) => [code, points[code].at]));

const coarse = await load("110m");
const world = {
  type: "FeatureCollection",
  features: coarse.features.map((f) => ({
    type: "Feature",
    properties: {},
    geometry: {
      type: f.geometry.type,
      coordinates: f.geometry.type === "Polygon"
        ? f.geometry.coordinates.map(roundRing)
        : f.geometry.coordinates.map((polygon) => polygon.map(roundRing)),
    },
  })),
};

const root = new URL("../Resources/", import.meta.url);
await writeFile(new URL("Geo/countries.json", root), JSON.stringify(countries) + "\n");
await writeFile(new URL("Map/world.js", root), `window.NetWatchWorld = ${JSON.stringify(world)};\n`);
console.log(`${Object.keys(countries).length} countries, ${world.features.length} outlines`);
