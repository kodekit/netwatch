// Connection map. The native app owns all data and calls NetWatchMap.update();
// this page only draws it and reports clicks back. Nothing here sends connection
// data over the network: the only requests are for the map style and its tiles.
(() => {
  "use strict";

  const dark = matchMedia("(prefers-color-scheme: dark)");
  const report = (type, value) =>
    window.webkit?.messageHandlers?.map?.postMessage({ type, value: value ?? null });

  addEventListener("error", (event) => report("problem", `${event.message} (${event.filename}:${event.lineno})`));

  const theme = () => {
    const css = getComputedStyle(document.documentElement);
    return Object.fromEntries(["allowed", "blocked", "unknown"]
      .map((name) => [name, css.getPropertyValue(`--${name}`).trim()]));
  };

  // Used when the tile service is unreachable or online maps are turned off.
  const offlineStyle = () => ({
    version: 8,
    sources: { world: { type: "geojson", data: window.NetWatchWorld ?? emptyCollection(),
                        attribution: "Natural Earth" } },
    layers: [
      { id: "sea", type: "background", paint: { "background-color": dark.matches ? "#17191c" : "#dbe3e6" } },
      { id: "land", type: "fill", source: "world",
        paint: { "fill-color": dark.matches ? "#26292d" : "#f4f4f1",
                 "fill-outline-color": dark.matches ? "#44484e" : "#c3c8c9" } },
    ],
  });
  const emptyCollection = () => ({ type: "FeatureCollection", features: [] });

  let map;
  let current = { origin: null, endpoints: [], selected: null };
  let styles = { light: null, dark: null };
  let offline = false;
  let originMarker = null;
  let fitted = false;
  const markers = new Map();

  /// Quadratic curve between two points, in projected space so it stays smooth.
  function arc(from, to, bend) {
    const a = maplibregl.MercatorCoordinate.fromLngLat(from);
    const b = maplibregl.MercatorCoordinate.fromLngLat(to);
    // Lift the middle of the curve towards the north, whichever way it runs.
    const side = b.x >= a.x ? 1 : -1;
    const cx = (a.x + b.x) / 2 + (b.y - a.y) * bend * side;
    const cy = (a.y + b.y) / 2 - (b.x - a.x) * bend * side;
    const points = [];
    for (let i = 0; i <= 40; i++) {
      const t = i / 40, u = 1 - t;
      const x = u * u * a.x + 2 * u * t * cx + t * t * b.x;
      const y = Math.min(.999, Math.max(.001, u * u * a.y + 2 * u * t * cy + t * t * b.y));
      const p = new maplibregl.MercatorCoordinate(x, y).toLngLat();
      points.push([p.lng, p.lat]);
    }
    return points;
  }

  /// Undefined until the style loads, and while a lost graphics context is being restored.
  const arcSource = () => (map.style ? map.getSource("arcs") : undefined);

  function arcs() {
    const { origin, endpoints, selected } = current;
    if (!origin) return emptyCollection();
    const features = [];
    for (const endpoint of endpoints) {
      endpoint.states.forEach((state, index) => features.push({
        type: "Feature",
        properties: {
          id: endpoint.id, state, incoming: !!endpoint.incoming,
          faded: selected !== null && selected !== endpoint.id,
        },
        geometry: { type: "LineString", coordinates: arc(origin, [endpoint.lon, endpoint.lat], .18 + index * .1) },
      }));
    }
    return { type: "FeatureCollection", features };
  }

  function addLayers() {
    if (arcSource()) return;
    const colors = theme();
    const paint = {
      "line-color": ["match", ["get", "state"], "allowed", colors.allowed, "blocked", colors.blocked, colors.unknown],
      "line-width": ["case", ["get", "faded"], 1.2, 2],
      "line-opacity": ["case", ["get", "faded"], .25, .85],
    };
    const layout = { "line-cap": "round" };
    map.addSource("arcs", { type: "geojson", data: arcs() });
    map.addLayer({ id: "arcs-out", type: "line", source: "arcs", filter: ["!", ["get", "incoming"]], layout, paint });
    map.addLayer({ id: "arcs-in", type: "line", source: "arcs", filter: ["get", "incoming"], layout,
                   paint: { ...paint, "line-dasharray": [1, 2] } });
  }

  /// The endpoint whose line is at a point on screen, allowing for an imprecise click. Null if there is none.
  function endpointAt({ x, y }) {
    if (!arcSource()) return null;
    for (const reach of [2, 8]) {
      const [hit] = map.queryRenderedFeatures([[x - reach, y - reach], [x + reach, y + reach]], { layers: ["arcs-out", "arcs-in"] });
      if (hit) return hit.properties.id;
    }
    return null;
  }

  function markerFor(endpoint) {
    let entry = markers.get(endpoint.id);
    if (entry) return entry;
    const element = document.createElement("button");
    element.append(document.createElement("i"));
    const label = element.appendChild(document.createElement("span"));
    label.className = "label";
    element.addEventListener("click", (event) => {
      event.stopPropagation();
      report("select", endpoint.id);
    });
    const marker = new maplibregl.Marker({ element }).setLngLat([endpoint.lon, endpoint.lat]).addTo(map);
    entry = { marker, element, label };
    markers.set(endpoint.id, entry);
    return entry;
  }

  function drawMarkers() {
    const { origin, endpoints, selected } = current;
    const live = new Set(endpoints.map((e) => e.id));
    for (const [id, entry] of markers) {
      if (!live.has(id)) { entry.marker.remove(); markers.delete(id); }
    }
    for (const endpoint of endpoints) {
      const { element, label } = markerFor(endpoint);
      const state = endpoint.states.length === 1 ? endpoint.states[0]
        : endpoint.states.includes("blocked") ? "blocked" : endpoint.states[0];
      for (const name of ["allowed", "blocked", "unknown"]) element.classList.toggle(name, name === state);
      element.classList.add("endpoint");
      element.classList.toggle("selected", endpoint.id === selected);
      element.setAttribute("aria-label", `${endpoint.title}, ${endpoint.detail}`);
      // textContent, never innerHTML: host names come from the network.
      label.textContent = endpoint.title;
      label.appendChild(document.createElement("small")).textContent = endpoint.detail;
    }
    if (!origin) { originMarker?.remove(); originMarker = null; }
    else if (originMarker) originMarker.setLngLat(origin);
    else {
      const element = document.createElement("div");
      element.className = "origin";
      originMarker = new maplibregl.Marker({ element }).setLngLat(origin).addTo(map);
    }
    placeLabels();
  }

  /// Shows labels in priority order (the native side sorts by traffic) and hides any that would overlap.
  function placeLabels() {
    const taken = [];
    if (originMarker) {
      const r = originMarker.getElement().getBoundingClientRect();
      taken.push({ left: r.left - 25, right: r.right + 25, top: r.top, bottom: r.bottom + 18 });
    }
    const ordered = [...current.endpoints].sort((a, b) =>
      (b.id === current.selected) - (a.id === current.selected));
    for (const { id } of ordered) {
      const { label } = markers.get(id);
      label.classList.remove("hidden");
      const r = label.getBoundingClientRect();
      const clash = taken.some((t) => r.left < t.right && r.right > t.left && r.top < t.bottom && r.bottom > t.top);
      if (clash) label.classList.add("hidden"); else taken.push(r);
    }
  }

  function fit(animate = true) {
    const { origin, endpoints } = current;
    const points = endpoints.map((e) => [e.lon, e.lat]);
    if (origin) points.push(origin);
    if (!points.length) return;
    const bounds = points.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(points[0], points[0]));
    map.fitBounds(bounds, { padding: { top: 70, bottom: 60, left: 80, right: 80 }, maxZoom: 5, animate });
  }

  function useOfflineStyle() {
    if (offline) return;
    offline = true;
    report("offline");
    map.setStyle(offlineStyle(), { diff: false });
  }

  function applyStyle() {
    const url = dark.matches ? styles.dark : styles.light;
    offline = !url;
    map.setStyle(url ?? offlineStyle(), { diff: false });
  }

  window.NetWatchMap = {
    start(options) {
      styles = options.styles;
      const url = dark.matches ? styles.dark : styles.light;
      offline = !url;
      map = new maplibregl.Map({
        container: "map", style: url ?? offlineStyle(), center: [10, 30], zoom: 1.2, minZoom: .5, maxZoom: 9,
        attributionControl: false, dragRotate: false, pitchWithRotate: false, fadeDuration: 0,
        renderWorldCopies: false,
        // Enough to pan back without loading again; the default keeps several screens per zoom level.
        maxTileCacheSize: 24,
        // Keeps Macs with two graphics processors on the efficient one.
        canvasContextAttributes: { powerPreference: "low-power" },
      });
      // macOS can reset graphics, for example when switching processors. MapLibre restores the map itself.
      // If that takes too long there is no working graphics processor, and the app says so.
      let giveUp;
      map.on("webglcontextlost", () => {
        report("problem", "Graphics context lost");
        giveUp = setTimeout(() => report("drawable", false), 5000);
      });
      map.on("webglcontextrestored", () => {
        clearTimeout(giveUp);
        report("drawable", true);
      });
      map.touchZoomRotate.disableRotation();
      map.addControl(new maplibregl.NavigationControl({ showCompass: false }), "bottom-right");
      map.addControl(new maplibregl.AttributionControl({ compact: false }), "bottom-left");
      map.on("style.load", addLayers);
      map.on("moveend", placeLabels);
      map.on("click", (event) => report("select", endpointAt(event.point)));
      map.on("mousemove", (event) => { map.getCanvas().style.cursor = endpointAt(event.point) ? "pointer" : ""; });
      map.once("idle", () => report("ready"));
      // A failed style means no base map at all; single failed tiles are left alone.
      map.on("error", (event) => {
        report("problem", String(event.error?.message ?? event.error));
        if (!map.isStyleLoaded() && !arcSource()) useOfflineStyle();
      });
      dark.addEventListener("change", applyStyle);
    },
    update(next) {
      current = next;
      arcSource()?.setData(arcs());
      drawMarkers();
      if (!fitted && next.endpoints.length) { fitted = true; fit(false); }
    },
    fit: () => fit(true),
    setStyles(next) { styles = next; applyStyle(); },
  };
})();
