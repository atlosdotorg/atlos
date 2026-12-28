// The background map, in the brand's quiet greys so that the dots stand out.
// Tiles come from the provider that the owner picked, never from Atlos.

const LAND = "#f5f4ef", WATER = "#d9dfdd", INK = "#2a2e2c", SOFT = "#5f6c66";

const width = (...stops) => ["interpolate", ["exponential", 1.6], ["zoom"], ...stops];
const name = ["coalesce", ["get", "name:latin"], ["get", "name_en"], ["get", "name"]];

const fill = (id, layer, color, filter, extra = {}) => ({
    id, type: "fill", source: "tiles", "source-layer": layer,
    ...(filter ? { filter } : {}), ...extra, paint: { "fill-color": color, ...(extra.paint || {}) },
});

const road = (id, classes, color, stops, minzoom) => ({
    id, type: "line", source: "tiles", "source-layer": "transportation", minzoom,
    filter: ["in", ["get", "class"], ["literal", classes]],
    layout: { "line-cap": "round", "line-join": "round" },
    paint: { "line-color": color, "line-width": width(...stops) },
});

const label = (id, layer, filter, layout, paint = {}, extra = {}) => ({
    id, type: "symbol", source: "tiles", "source-layer": layer, filter, ...extra,
    layout: { "text-field": name, "text-font": ["Noto Sans Regular"], "text-max-width": 8, ...layout },
    paint: { "text-color": INK, "text-halo-color": LAND, "text-halo-width": 1.5, ...paint },
});

const openfreemap = () => ({
    version: 8,
    glyphs: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf",
    sources: { tiles: { type: "vector", url: "https://tiles.openfreemap.org/planet" } },
    layers: [
        { id: "background", type: "background", paint: { "background-color": LAND } },
        fill("town", "landuse", "#eeeee9", ["in", ["get", "class"], ["literal", ["residential", "suburb", "neighbourhood"]]]),
        fill("industry", "landuse", "#ebece7", ["in", ["get", "class"], ["literal", ["industrial", "commercial", "railway", "military"]]]),
        fill("green", "landcover", "#e6e9e4", ["in", ["get", "class"], ["literal", ["wood", "grass", "wetland"]]]),
        fill("water", "water", WATER),
        { id: "river", type: "line", source: "tiles", "source-layer": "waterway", paint: { "line-color": "#cfd7d4", "line-width": width(9, 0.5, 13, 1.2, 16, 3.5) } },
        road("path", ["path", "track"], "#dcdfdb", [13, 0.5, 16, 1.2], 14),
        road("street", ["minor", "service"], "#dcdfdb", [9, 0.1, 13, 0.8, 16, 5], 13),
        road("tertiary", ["tertiary"], "#d3d8d4", [9, 0.3, 13, 2, 16, 11], 10.5),
        road("secondary", ["secondary"], "#cdd3cf", [9, 0.6, 13, 2.6, 16, 13], 8.5),
        road("primary", ["primary", "trunk"], "#b9c2be", [7, 0.5, 13, 3.4, 16, 16], 7),
        road("motorway", ["motorway"], "#a9b4af", [5, 0.4, 9, 1.6, 13, 4.4, 16, 19], 5),
        road("rail", ["rail"], "#c0c7c3", [9, 0.6, 13, 1.2, 16, 2], 9),
        {
            id: "border", type: "line", source: "tiles", "source-layer": "boundary",
            filter: ["all", ["<=", ["get", "admin_level"], 4], ["!=", ["get", "maritime"], 1]],
            paint: {
                "line-color": "#a9b4af", "line-dasharray": [3, 2],
                "line-width": ["case", ["==", ["get", "admin_level"], 2], 1.1, 0.5],
                "line-opacity": ["case", ["==", ["get", "disputed"], 1], 0.6, 1],
            },
        },
        fill("building", "building", "#e0e2dd", null, {
            minzoom: 12.8,
            paint: { "fill-opacity": ["interpolate", ["linear"], ["zoom"], 12.8, 0, 13.8, 1] },
        }),
        label("street-name", "transportation_name", ["in", ["get", "class"], ["literal", ["primary", "secondary", "tertiary", "minor", "trunk"]]],
            { "symbol-placement": "line", "symbol-spacing": 300, "text-size": ["interpolate", ["linear"], ["zoom"], 13.6, 10.5, 16, 13] },
            { "text-color": SOFT }, { minzoom: 13.6 }),
        label("village", "place", ["in", ["get", "class"], ["literal", ["village", "suburb", "hamlet"]]],
            { "text-size": 12, "text-offset": [0, -1.2] }, { "text-color": SOFT }, { minzoom: 10.5, maxzoom: 15 }),
        label("town-name", "place", ["==", ["get", "class"], "town"],
            { "text-size": 13.5, "text-offset": [0, -1.3], "symbol-sort-key": ["get", "rank"] }, {}, { minzoom: 7.5, maxzoom: 15 }),
        label("city", "place", ["==", ["get", "class"], "city"],
            { "text-size": 16, "text-offset": [0, -1.2], "symbol-sort-key": ["get", "rank"] }, {}, { minzoom: 4, maxzoom: 14 }),
        label("country", "place", ["==", ["get", "class"], "country"],
            { "text-field": ["coalesce", ["get", "name_en"], name], "text-size": 14, "text-letter-spacing": 0.08, "symbol-sort-key": ["get", "rank"] }, { "text-color": SOFT }, { maxzoom: 7 }),
    ],
});

// Country outlines from Natural Earth, which ship with the site
const outline = (land, borders) => ({
    version: 8,
    sources: {
        land: { type: "geojson", data: land, attribution: "Made with Natural Earth" },
        borders: { type: "geojson", data: borders },
    },
    layers: [
        { id: "background", type: "background", paint: { "background-color": WATER } },
        { id: "land", type: "fill", source: "land", paint: { "fill-color": LAND } },
        { id: "borders", type: "line", source: "borders", paint: { "line-color": "#a9b4af", "line-width": 0.8 } },
    ],
});

const loadScript = src => new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = src;
    script.onload = resolve;
    script.onerror = reject;
    document.head.append(script);
});

export async function mapStyle({ provider, style }) {
    if (provider == "custom") return style;
    if (provider == "openfreemap") return openfreemap();
    await loadScript("assets/outline.js");
    return outline(window.OUTLINE.land, window.OUTLINE.borders);
}
