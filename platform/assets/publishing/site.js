// The public site: a map, cards and a table of incidents, with the incident
// itself in a panel on the right. It runs entirely in the reader's browser, from
// the data in `data.js` (see `Platform.Publishing.Renderer`).
//
// Everything in SITE was written by people, so it only ever reaches the page as
// text. Never build HTML from it.

import maplibregl from "maplibre-gl";
import "maplibre-gl/dist/maplibre-gl.css";
import "./site.css";
import wordmark from "./atlos.svg";
import { mapStyle } from "./map_style.js";

const SITE = window.SITE;
const PANEL_WIDTH = 432;
const phone = window.matchMedia("(max-width: 760px)");
// No room for both the map and the cards over it; the same height is in the CSS
const short = window.matchMedia("(max-height: 560px)");
const calm = window.matchMedia("(prefers-reduced-motion: reduce)");

// ---------------------------------------------------------------- Small helpers

const h = (tag, props = {}, ...children) => {
    const el = document.createElement(tag);
    for (const [key, value] of Object.entries(props)) {
        if (value === undefined || value === null || value === false) continue;
        if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
        else el.setAttribute(key, value === true ? "" : value);
    }
    el.append(...children.flat(Infinity).filter(c => c !== null && c !== undefined && c !== false));
    return el;
};

const ICONS = {
    map: "M9 6.75V15m6-6v8.25m.503 3.498l4.875-2.437c.381-.19.622-.58.622-1.006V4.82c0-.836-.88-1.38-1.628-1.006l-3.869 1.934c-.317.159-.69.159-1.006 0L9.503 3.252a1.125 1.125 0 00-1.006 0L3.622 5.689C3.24 5.88 3 6.27 3 6.695V19.18c0 .836.88 1.38 1.628 1.006l3.869-1.934c.317-.159.69-.159 1.006 0l4.994 2.497c.317.158.69.158 1.006 0z",
    cards: "M3.75 6A2.25 2.25 0 016 3.75h2.25A2.25 2.25 0 0110.5 6v2.25a2.25 2.25 0 01-2.25 2.25H6a2.25 2.25 0 01-2.25-2.25V6zM3.75 15.75A2.25 2.25 0 016 13.5h2.25a2.25 2.25 0 012.25 2.25V18a2.25 2.25 0 01-2.25 2.25H6A2.25 2.25 0 013.75 18v-2.25zM13.5 6a2.25 2.25 0 012.25-2.25H18A2.25 2.25 0 0120.25 6v2.25A2.25 2.25 0 0118 10.5h-2.25a2.25 2.25 0 01-2.25-2.25V6zM13.5 15.75a2.25 2.25 0 012.25-2.25H18a2.25 2.25 0 012.25 2.25V18A2.25 2.25 0 0118 20.25h-2.25A2.25 2.25 0 0113.5 18v-2.25z",
    table: "M8.25 6.75h12M8.25 12h12m-12 5.25h12M3.75 6.75h.007v.008H3.75V6.75zm0 5.25h.007v.008H3.75V12zm0 5.25h.007v.008H3.75v-.008z",
    down: "M19.5 8.25l-7.5 7.5-7.5-7.5",
    up: "M4.5 15.75l7.5-7.5 7.5 7.5",
    close: "M6 18L18 6M6 6l12 12",
    previous: "M15.75 19.5L8.25 12l7.5-7.5",
    next: "M8.25 4.5l7.5 7.5-7.5 7.5",
    search: "M21 21l-5.197-5.197m0 0A7.5 7.5 0 105.196 5.196a7.5 7.5 0 0010.607 10.607z",
    expand: "M3.75 3.75v4.5m0-4.5h4.5m-4.5 0L9 9M20.25 20.25v-4.5m0 4.5h-4.5m4.5 0L15 15M3.75 20.25v-4.5m0 4.5h4.5m-4.5 0L9 15M20.25 3.75h-4.5m4.5 0v4.5m0-4.5L15 9",
    play: "M5.25 5.653c0-.856.917-1.398 1.667-.986l11.54 6.347a1.125 1.125 0 010 1.972l-11.54 6.347a1.125 1.125 0 01-1.667-.986V5.653z",
    check: "M4.5 12.75l6 6 9-13.5",
};

const icon = (name, size = 18, weight = 1.4) => {
    const ns = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(ns, "svg");
    const path = document.createElementNS(ns, "path");
    for (const [k, v] of Object.entries({ fill: "none", viewBox: "0 0 24 24", stroke: "currentColor", "stroke-width": weight, width: size, height: size, "aria-hidden": "true" })) svg.setAttribute(k, v);
    for (const [k, v] of Object.entries({ d: ICONS[name], "stroke-linecap": "round", "stroke-linejoin": "round" })) path.setAttribute(k, v);
    svg.append(path);
    return svg;
};

const plural = (n, word) => `${n.toLocaleString()} ${word}${n == 1 ? "" : "s"}`;
const plain = text => text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

const formatDate = (iso, month = "long") => {
    const date = new Date(`${iso}T00:00:00Z`);
    return isNaN(date) ? iso : date.toLocaleDateString("en-GB", { day: "numeric", month, year: "numeric", timeZone: "UTC" });
};

// "17 to 19 October 2026", with no part said twice
const formatDates = (first, last) => {
    const [a, b] = [formatDate(first), formatDate(last)];
    if (a == b) return a;
    const [x, y] = [a.split(" "), b.split(" ")];
    while (x.length > 1 && x[x.length - 1] == y[y.length - 1]) { x.pop(); y.pop(); }
    return `${x.join(" ")} to ${b}`;
};

const webAddress = text => {
    try {
        const url = new URL(text);
        return ["http:", "https:"].includes(url.protocol) ? url : null;
    } catch {
        return null;
    }
};

const outside = (href, ...children) => h("a", { href, target: "_blank", rel: "noopener noreferrer nofollow" }, ...children);

// Text with its web addresses made into links
const linked = text => text.split(/(https?:\/\/[^\s<>"')\]]+)/).map((part, i) =>
    i % 2 && webAddress(part) ? outside(part, part.replace(/^https?:\/\/(www\.)?/, "").replace(/^(.{48}).+$/, "$1…")) : part);

// ------------------------------------------------------------------ The incidents

const all = SITE.incidents;
const isChoice = field => ["select", "multi_select"].includes(field.type) && field.id != "geolocation_resolution";
const positionOf = test => {
    const i = SITE.fields.findIndex(test);
    return i < 0 ? null : i;
};

const PLACE = positionOf(f => f.id == "geolocation");
const DATE = positionOf(f => f.id == "date") ?? positionOf(f => f.type == "date");
const CHOICES = SITE.fields.map((_, i) => i).filter(i => isChoice(SITE.fields[i]));

const valueOf = (incident, i) => (i === null ? undefined : incident.fields[i]);
const valuesOf = (incident, i) => [valueOf(incident, i) ?? []].flat();

const show = (value, field) => {
    if (Array.isArray(value)) return value.join(", ");
    if (field.type == "location") return `${value.lat.toFixed(5)}, ${value.lon.toFixed(5)}`;
    if (field.type == "date") return formatDate(value);
    if (field.type == "time") return String(value).slice(0, 5);
    return String(value);
};

for (const incident of all) {
    incident.files = incident.sources.flatMap(s => s.files || []);
    incident.cover = incident.files.find(f => f.small);
    incident.place = valueOf(incident, PLACE);
    incident.date = valueOf(incident, DATE);
    incident.tag = CHOICES.length ? valuesOf(incident, CHOICES[0])[0] : undefined;
    incident.text = plain([
        incident.title, incident.ref,
        ...Object.entries(incident.fields).map(([i, value]) => show(value, SITE.fields[i])),
        ...incident.sources.map(s => s.url || ""),
    ].join("\n"));
}
if (DATE !== null) all.sort((a, b) => (b.date || "").localeCompare(a.date || ""));

const bySlug = new Map(all.map(i => [i.slug, i]));
const hasPictures = all.some(i => i.cover);

// Columns have to be short to fit in a table
const COLUMNS = [
    ...(DATE === null ? [] : [DATE]),
    ...SITE.fields.map((_, i) => i).filter(i => i !== DATE && i !== PLACE && SITE.fields[i].id != "geolocation_resolution" &&
        (isChoice(SITE.fields[i]) || all.every(x => !valueOf(x, i) || show(valueOf(x, i), SITE.fields[i]).length <= 40))),
].slice(0, 4);

// ------------------------------------------------------------------------ State

// The address says everything about what is on screen, so any view can be shared.
// It is kept after the #, so the site works on any host, and from a folder.
const state = { intro: false, view: "map", slug: null, q: "", picked: {}, from: "", to: "", sort: null, down: false };
const shownGraphic = new Set();
let results = all;

const readAddress = () => {
    const [path, query] = location.hash.replace(/^#\/?/, "").split("?");
    const [view, slug] = path.split("/").map(decodeURIComponent);
    const params = new URLSearchParams(query);
    state.intro = Boolean(SITE.intro) && !view;
    state.view = ["map", "cards", "table"].includes(view) ? view : "map";
    state.slug = bySlug.has(slug) ? slug : null;
    state.q = params.get("q") || "";
    state.from = params.get("from") || "";
    state.to = params.get("to") || "";
    state.picked = {};
    for (const i of CHOICES) {
        const values = params.getAll(SITE.fields[i].id);
        if (values.length) state.picked[i] = new Set(values);
    }
};

const address = () => {
    if (state.intro) return "#";
    const params = new URLSearchParams();
    if (state.q) params.set("q", state.q);
    if (state.from) params.set("from", state.from);
    if (state.to) params.set("to", state.to);
    for (const [i, values] of Object.entries(state.picked)) for (const v of values) params.append(SITE.fields[i].id, v);
    const query = params.toString();
    return `#/${state.view}${state.slug ? "/" + encodeURIComponent(state.slug) : ""}${query ? "?" + query : ""}`;
};

const go = (change, { replace = false } = {}) => {
    Object.assign(state, change);
    history[replace ? "replaceState" : "pushState"](null, "", address());
    render();
};

const matches = (incident, except) => {
    if (except != "date") {
        if (state.from && !(incident.date >= state.from)) return false;
        if (state.to && !(incident.date <= state.to)) return false;
    }
    for (const [i, values] of Object.entries(state.picked))
        if (i != except && !valuesOf(incident, i).some(v => values.has(v))) return false;
    return plain(state.q).split(/\s+/).every(word => incident.text.includes(word));
};

const activeFilters = () => Object.keys(state.picked).length + (state.from || state.to ? 1 : 0);

const sorted = list => {
    if (state.sort === null) return list;
    const key = i => (state.sort == "title" ? i.title : valueOf(i, state.sort) === undefined ? "" : String(valueOf(i, state.sort)));
    return [...list].sort((a, b) => {
        const [x, y] = [key(a), key(b)];
        // Incidents without a value go last, whichever way round
        if (!x || !y) return x ? -1 : y ? 1 : 0;
        return x.localeCompare(y, undefined, { numeric: true }) * (state.down ? -1 : 1);
    });
};

// -------------------------------------------------------------------- Page parts

const eyebrow = incident => (incident.tag || incident.date) &&
    h("div", { class: "eyebrow" }, incident.tag, incident.date && h("span", {}, formatDate(incident.date, "short")));

const picture = incident => {
    if (incident.cover && incident.graphic && !shownGraphic.has(incident.slug)) return h("div", { class: "covered" }, "Graphic content");
    if (incident.cover) return h("img", { src: incident.cover.small, alt: "", loading: "lazy", decoding: "async" });
    return h("div", { class: "covered" });
};

const openIncident = slug => event => {
    event?.preventDefault();
    go({ slug }, { replace: Boolean(state.slug) });
};

const incidentLink = (incident, cls, ...children) => {
    const params = location.hash.split("?")[1];
    return h("a", {
        class: cls, "data-slug": incident.slug, onclick: openIncident(incident.slug),
        href: `#/${state.view}/${encodeURIComponent(incident.slug)}${params ? "?" + params : ""}`,
    }, ...children);
};

const card = incident => incidentLink(incident, "card",
    hasPictures && h("div", { class: "picture" }, picture(incident), incident.cover?.kind == "video" && h("i", { class: "play" }, icon("play", 16))),
    h("div", { class: "words" }, eyebrow(incident), h("p", {}, incident.title)));

const row = incident => incidentLink(incident, "row",
    h("span", { class: "what" }, hasPictures && h("span", { class: "picture" }, picture(incident)), h("span", {}, h("p", {}, incident.title), eyebrow(incident))),
    COLUMNS.map(i => h("span", { class: "cell" }, valueOf(incident, i) === undefined ? "" : i === DATE ? formatDate(incident.date, "short") : show(valueOf(incident, i), SITE.fields[i]))));

// Adds items as the reader scrolls. Tens of thousands at once would freeze the page.
const lazyList = (container, scroller, make, step) => {
    let items = [], count = 0, observer;
    const end = h("div", { class: "end" });
    const more = () => {
        const next = items.slice(count, count + step);
        count += next.length;
        end.before(...next.map(make));
        markSelected();
        if (count >= items.length) observer.disconnect();
    };
    return {
        set(list) {
            observer?.disconnect();
            items = list;
            count = 0;
            container.replaceChildren(end);
            observer = new IntersectionObserver(entries => entries.some(e => e.isIntersecting) && more(), { root: scroller, rootMargin: "900px" });
            more();
            if (count < items.length) observer.observe(end);
        },
        // So that an incident opened from elsewhere can be scrolled to
        reach(slug) {
            const index = items.findIndex(i => i.slug == slug);
            while (index >= count && count < items.length) more();
        },
    };
};

const markSelected = () => {
    for (const el of document.querySelectorAll("[data-slug]")) el.classList.toggle("selected", el.dataset.slug == state.slug);
};

const el = {};
const buildPage = () => {
    const contact = SITE.contact && (SITE.contact.includes("@") && !webAddress(SITE.contact)
        ? h("a", { href: `mailto:${SITE.contact}?subject=${encodeURIComponent(`Correction: ${SITE.name}`)}` }, "Report a correction")
        : webAddress(SITE.contact) && outside(SITE.contact, "Report a correction"));

    // The project's name is always beside or under it, so the image needs no text of its own
    const image = SITE.header && h("img", { src: SITE.header.path, alt: "" });
    const banner = image && SITE.header.style == "banner";
    if (banner) document.body.append(h("div", { class: "banner" }, image));
    el.header = h("header", {},
        h("button", { class: "name", onclick: () => go({ intro: Boolean(SITE.intro), slug: null }) }, !banner && image, h("span", {}, SITE.name)),
        h("i", {}),
        SITE.intro && h("button", { class: "about", onclick: () => go({ intro: true, slug: null }) }, "About"),
        contact && h("span", { class: "contact" }, contact),
        h("a", { class: "made", href: "https://atlos.org", target: "_blank", rel: "noopener" }, "Made with ", h("img", { src: wordmark, alt: "Atlos" })));

    el.map = h("div", { id: "map", role: "region", "aria-label": "Map of incidents" });
    el.strip = h("div", { class: "strip" });
    el.cards = h("div", { class: "cards" });
    el.cardsScroll = h("div", { class: "scroll", id: "cards" }, el.cards);
    el.rows = h("div", {});
    el.tableHead = h("div", { class: "row head" });
    el.tableScroll = h("div", { class: "scroll", id: "table", style: `--columns:${COLUMNS.length}` }, el.tableHead, el.rows);
    el.search = h("input", { type: "search", placeholder: "Search incidents", "aria-label": "Search incidents", autocomplete: "off", spellcheck: "false" });
    el.search.addEventListener("input", () => go({ q: el.search.value }, { replace: true }));
    el.switch = h("div", { class: "switch", role: "group", "aria-label": "View" },
        ["map", "cards", "table"].map(v => h("button", { "data-view": v, onclick: () => go({ view: v }) }, icon(v), v[0].toUpperCase() + v.slice(1))));
    el.filters = h("div", { class: "filters" });
    el.count = h("div", { class: "eyebrow count", role: "status" });
    el.bar = h("div", { class: "bar" }, h("div", { class: "tools" }, el.switch, h("label", { class: "search" }, icon("search"), el.search), el.filters), el.count);
    el.none = h("div", { class: "none" }, h("p", {}, "No incidents match."),
        h("button", { class: "button", onclick: () => go({ q: "", picked: {}, from: "", to: "" }) }, "Clear search and filters"));
    el.intro = SITE.intro ? intro() : h("div", {});
    el.panel = h("aside", { class: "panel", "aria-label": "Incident", tabindex: "-1" });
    el.main = h("main", {}, el.intro, el.map, el.cardsScroll, el.tableScroll, el.none, el.strip, el.bar, el.panel);
    document.body.append(el.header, el.main);

    el.cardList = lazyList(el.cards, el.cardsScroll, card, 48);
    el.rowList = lazyList(el.rows, el.tableScroll, row, 80);
    el.stripList = lazyList(el.strip, el.strip, card, 12);
};

const intro = () => {
    const dates = all.map(i => i.date).filter(Boolean).sort();
    const [first, last] = [dates[0], dates[dates.length - 1]];
    const facts = [
        first && ["Dates", formatDates(first, last)],
        ["Incidents", all.length.toLocaleString()],
        ["Published", formatDate(SITE.published)],
    ].filter(Boolean);
    return h("section", { class: "intro" }, h("div", {},
        h("h1", {}, SITE.intro.headline || SITE.name),
        (SITE.intro.text || SITE.description || "").split(/\n+/).filter(Boolean).map(p => h("p", { class: "lead" }, linked(p))),
        h("div", { class: "actions" },
            h("button", { class: "button primary", onclick: () => go({ intro: false, view: "map" }) }, "Explore the map"),
            h("button", { class: "button", onclick: () => go({ intro: false, view: "cards" }) }, "Browse the cards")),
        h("dl", {}, facts.map(([k, v]) => h("div", {}, h("dt", {}, k), h("dd", {}, v))))));
};

// ---------------------------------------------------------------------- Filters

let openMenu = null;

const pick = (i, value) => {
    const values = new Set(state.picked[i]);
    values.has(value) ? values.delete(value) : values.add(value);
    const picked = { ...state.picked, [i]: values };
    if (!values.size) delete picked[i];
    go({ picked }, { replace: true });
};

const options = i => {
    const counts = new Map();
    for (const incident of all) for (const v of valuesOf(incident, i)) counts.set(v, counts.get(v) || 0);
    for (const incident of all) if (matches(incident, i)) for (const v of valuesOf(incident, i)) counts.set(v, counts.get(v) + 1);
    return [...counts].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([value, n]) => {
        const on = Boolean(state.picked[i]?.has(value));
        return h("button", { class: "option", role: "menuitemcheckbox", "aria-checked": String(on), "data-option": value, onclick: () => pick(i, value) },
            h("i", { class: "box" }, on && icon("check", 13, 2.4)), h("span", {}, value), h("b", {}, String(n)));
    });
};

const dateInputs = () => h("div", { class: "dates" },
    ["from", "to"].map(end => {
        const input = h("input", { type: "date", value: state[end], "data-date": end });
        input.addEventListener("change", () => go({ [end]: input.value }, { replace: true }));
        return h("label", {}, end == "from" ? "From" : "To", input);
    }));

const renderFilters = () => {
    const kinds = [...CHOICES, ...(DATE === null ? [] : ["date"])];
    const room = phone.matches ? 0 : Math.max(0, Math.floor((el.bar.clientWidth - 316 - 210) / 152));
    // If they don't all fit, they share one menu
    const pills = kinds.length <= room ? kinds.map(k => [k]) : kinds.length ? [kinds] : [];

    const buttons = pills.map(group => {
        const single = group.length == 1 && kinds.length <= room;
        const key = single ? String(group[0]) : "all";
        const label = k => (k == "date" ? "Date" : SITE.fields[k].label);
        const active = single ? (key == "date" ? Boolean(state.from || state.to) : Boolean(state.picked[key])) : activeFilters() > 0;
        const text = !single ? `Filters${active ? ` (${activeFilters()})` : ""}`
            : active && key != "date" ? [...state.picked[key]][0] + (state.picked[key].size > 1 ? ` +${state.picked[key].size - 1}` : "")
                : label(group[0]);
        const part = k => (k == "date" ? dateInputs() : options(k));
        const menu = openMenu == key && h("div", { class: "menu" },
            single ? part(group[0]) : group.map(k => h("fieldset", {}, h("legend", { class: "eyebrow muted" }, label(k)), part(k))),
            active && h("button", { class: "clear", onclick: () => go(!single ? { picked: {}, from: "", to: "" } : key == "date" ? { from: "", to: "" } : { picked: Object.fromEntries(Object.entries(state.picked).filter(([k]) => k != key)) }, { replace: true }) }, "Clear"));
        return h("div", { class: "filter" },
            h("button", { class: `pill${active ? " on" : ""}`, "data-filter": key, "aria-haspopup": "true", "aria-expanded": String(openMenu == key), onclick: () => { openMenu = openMenu == key ? null : key; renderFilters(); } },
                h("span", {}, text), icon("down", 14, 1.8)),
            menu);
    });

    // Rebuilding the menu must not lose the reader's place in it
    const focus = document.activeElement?.closest(".filters") && document.activeElement.dataset;
    const find = focus && (focus.option !== undefined ? `[data-option="${CSS.escape(focus.option)}"]` : focus.date ? `[data-date="${focus.date}"]` : focus.filter ? `[data-filter="${CSS.escape(focus.filter)}"]` : null);
    const scroll = el.filters.querySelector(".menu")?.scrollTop;
    el.filters.replaceChildren(...buttons);
    if (scroll) { const menu = el.filters.querySelector(".menu"); if (menu) menu.scrollTop = scroll; }
    if (find) el.filters.querySelector(find)?.focus();
};

// ----------------------------------------------------------------- The incident

const step = by => {
    const index = results.findIndex(i => i.slug == state.slug);
    const next = results[index + by];
    if (next) go({ slug: next.slug }, { replace: true });
};

const player = (file, title) => {
    if (file.kind == "video") return h("video", { src: file.path, poster: file.small, controls: true, playsinline: true, preload: "none" });
    if (file.kind == "audio") return h("audio", { src: file.path, controls: true, preload: "none" });
    return h("img", { src: file.path, alt: title });
};

const lightbox = (incident, files, start) => {
    let at = start;
    const stage = h("div", { class: "stage" });
    const dialog = h("dialog", { class: "lightbox", "aria-label": incident.title });
    const move = by => { at = (at + by + files.length) % files.length; draw(); };
    const draw = () => stage.replaceChildren(player(files[at], incident.title),
        h("div", { class: "caption" }, h("b", {}, incident.title), h("span", { class: "eyebrow muted" }, [incident.date && formatDate(incident.date, "short"), files.length > 1 && `${at + 1} of ${files.length}`].filter(Boolean).join(" · "))));
    dialog.append(stage,
        files.length > 1 && h("button", { class: "round previous", "aria-label": "Previous", onclick: () => move(-1) }, icon("previous", 22)),
        files.length > 1 && h("button", { class: "round next", "aria-label": "Next", onclick: () => move(1) }, icon("next", 22)),
        h("button", { class: "round close", "aria-label": "Close", onclick: () => dialog.close() }, icon("close", 24)));
    for (const child of [...dialog.childNodes]) if (child.nodeType == 3) child.remove();
    dialog.addEventListener("click", e => (e.target == dialog || e.target == stage) && dialog.close());
    dialog.addEventListener("keydown", e => {
        if (e.key == "ArrowLeft" || e.key == "ArrowRight") { e.stopPropagation(); if (files.length > 1) move(e.key == "ArrowLeft" ? -1 : 1); }
    });
    dialog.addEventListener("close", () => dialog.remove());
    document.body.append(dialog);
    draw();
    dialog.showModal();
};

const mediaBox = incident => {
    const files = incident.files.filter(f => f.kind == "image" || f.kind == "video");
    if (!files.length) return null;
    const box = h("div", { class: "media" });
    if (incident.graphic && !shownGraphic.has(incident.slug)) {
        box.append(h("div", { class: "covered warning" }, h("p", {}, "This incident includes graphic content."),
            h("button", { class: "button", onclick: () => { shownGraphic.add(incident.slug); drawPanel(); refreshPictures(incident); } }, "Show it")));
        return box;
    }
    let at = 0;
    const draw = () => {
        const file = files[at];
        box.replaceChildren(h("div", { class: "large" },
            file.kind == "video" ? player(file, incident.title) : h("button", { "aria-label": "Enlarge the picture", onclick: () => lightbox(incident, files, at) }, player(file, incident.title), h("i", { class: "expand" }, icon("expand", 17, 1.6)))));
        if (files.length > 1) box.append(h("div", { class: "thumbs" }, files.map((f, i) =>
            h("button", { class: i == at ? "on" : "", "aria-label": `Picture ${i + 1} of ${files.length}`, onclick: () => { at = i; draw(); } }, h("img", { src: f.small, alt: "", loading: "lazy" }), f.kind == "video" && h("i", { class: "play" }, icon("play", 12))))));
    };
    draw();
    return box;
};

const refreshPictures = incident => {
    for (const old of document.querySelectorAll(`[data-slug="${CSS.escape(incident.slug)}"] .picture`)) old.replaceChildren(picture(incident));
};

const drawPanel = () => {
    const incident = bySlug.get(state.slug);
    if (!incident) return;
    const index = results.indexOf(incident);
    const facts = SITE.fields.map((field, i) => {
        const value = valueOf(incident, i);
        if (value === undefined || value === null) return null;
        const text = show(value, field);
        return h("div", { class: text.length > 90 ? "long" : "" }, h("dt", {}, field.label),
            h("dd", { class: field.type == "location" ? "mono" : "" }, field.type == "text" ? linked(text) : text));
    });
    const sources = incident.sources.map((source, i) => {
        const url = source.url && webAddress(source.url);
        const documents = (source.files || []).filter(f => f.kind == "document" || f.kind == "audio");
        return h("li", {},
            url ? outside(url.href, url.host.replace(/^www\./, "") + (url.pathname.length > 1 ? url.pathname : "").replace(/^(.{34}).+$/, "$1…")) : h("span", {}, "Provided to the project"),
            documents.map(f => f.kind == "audio" ? player(f) : h("a", { href: f.path, target: "_blank" }, "Saved page (PDF)")));
    });
    el.panel.replaceChildren(
        h("div", { class: "top" },
            h("button", { "aria-label": "Previous incident", disabled: index <= 0, onclick: () => step(-1) }, icon("previous", 16, 1.8)),
            h("button", { "aria-label": "Next incident", disabled: index < 0 || index >= results.length - 1, onclick: () => step(1) }, icon("next", 16, 1.8)),
            index >= 0 && h("span", { class: "mono" }, `${index + 1}/${results.length}`),
            h("i", {}),
            h("button", { class: "close", onclick: close }, "Close", icon("close", 16, 1.8))),
        h("div", { class: "body" },
            mediaBox(incident) || "",
            h("div", { class: "text" },
                h("div", { class: "eyebrow" }, incident.ref),
                h("h1", {}, incident.title),
                h("dl", {}, facts),
                sources.length ? h("section", { class: "sources" }, h("h2", { class: "eyebrow muted" }, sources.length == 1 ? "Source" : "Sources"), h("ol", {}, sources)) : "")));
};

const close = () => go({ slug: null });

// ------------------------------------------------------------------------ The map

let map, mapReady = false, shownOnMap = null, hoverPopup, hovered = null;
const placed = all.filter(i => i.place);

const points = list => ({
    type: "FeatureCollection",
    features: list.filter(i => i.place).map(i => ({ type: "Feature", properties: { slug: i.slug }, geometry: { type: "Point", coordinates: [i.place.lon, i.place.lat] } })),
});

const bounds = list => list.reduce((b, i) => b.extend([i.place.lon, i.place.lat]), new maplibregl.LngLatBounds());

const mapPadding = () => state.intro ? { top: 50, bottom: 50, left: 50, right: 50 }
    : phone.matches ? { top: 130, bottom: short.matches ? 50 : 250, left: 40, right: 40 }
        : { top: 120, bottom: 60, left: 60, right: 60 + (state.slug ? PANEL_WIDTH : 0) };

const fit = (list, animate = true) => {
    const shown = list.filter(i => i.place);
    if (shown.length) map.fitBounds(bounds(shown), { padding: mapPadding(), maxZoom: 14, animate: animate && !calm.matches, duration: 900 });
};

const buildMap = async () => {
    map = new maplibregl.Map({
        container: el.map, style: { version: 8, sources: {}, layers: [{ id: "background", type: "background", paint: { "background-color": "#f5f4ef" } }] },
        center: [10, 25], zoom: 1.2, attributionControl: false, dragRotate: false, pitchWithRotate: false, touchPitch: false,
    });
    map.touchZoomRotate.disableRotation();
    map.addControl(new maplibregl.AttributionControl({ compact: false }), "bottom-right");
    map.addControl(new maplibregl.NavigationControl({ showCompass: false }), "bottom-left");
    if (placed.length) fit(placed, false);
    window.addEventListener("resize", () => state.intro && fit(placed, false));

    // The dots are drawn whatever happens to the background, so that a map
    // provider's outage doesn't take the incidents with it.
    const addDots = () => {
        if (map.getSource("incidents")) return;
        map.addSource("incidents", { type: "geojson", data: points(results), promoteId: "slug" });
        const grow = (a, b, c) => ["interpolate", ["linear"], ["zoom"], 3, a, 9, b, 14, c];
        map.addLayer({ id: "halo", type: "circle", source: "incidents", filter: ["==", ["get", "slug"], ""], paint: { "circle-radius": 21, "circle-color": "rgba(255,121,0,.18)", "circle-stroke-color": "#ff7900", "circle-stroke-width": 1.5 } });
        const over = (a, b) => ["case", ["boolean", ["feature-state", "over"], false], a, b];
        map.addLayer({
            id: "dots", type: "circle", source: "incidents",
            paint: { "circle-radius": grow(over(6, 3.5), over(8, 5.5), over(11, 8.5)), "circle-color": "#ff7900", "circle-stroke-color": "#fff", "circle-stroke-width": grow(0.6, 1, 1.5) },
        });
        mapReady = true;
        shownOnMap = null;
        drawMap();
    };
    map.on("styledata", () => map.isStyleLoaded() || map.style?._loaded ? addDots() : null);
    map.on("error", () => {});

    const under = point => {
        const [x, y] = [point.x, point.y];
        return map.getLayer("dots") ? [...new Set(map.queryRenderedFeatures([[x - 3, y - 3], [x + 3, y + 3]], { layers: ["dots"] }).map(f => f.properties.slug))].map(s => bySlug.get(s)) : [];
    };
    const hover = slug => {
        if (slug == hovered) return;
        for (const [s, over] of [[hovered, false], [slug, true]]) if (s) map.setFeatureState({ source: "incidents", id: s }, { over });
        hovered = slug;
        hoverPopup?.remove();
        const incident = bySlug.get(slug);
        if (!incident || phone.matches || slug == state.slug) return;
        hoverPopup = new maplibregl.Popup({ closeButton: false, closeOnClick: false, offset: 16, maxWidth: "300px", className: "hover" })
            .setLngLat([incident.place.lon, incident.place.lat]).setDOMContent(card(incident)).addTo(map);
    };
    let chooser;
    map.on("mousemove", e => {
        const found = state.intro ? [] : under(e.point);
        map.getCanvas().style.cursor = found.length ? "pointer" : "";
        hover(found[0]?.slug ?? null);
    });
    map.getCanvas().addEventListener("mouseleave", () => hover(null));
    map.on("click", e => {
        chooser?.remove();
        if (state.intro) return go({ intro: false, view: "map" });
        const found = under(e.point);
        if (!found.length) return;
        hover(null);
        const spot = i => map.project([i.place.lon, i.place.lat]);
        // Dots right on top of each other can't be told apart by zooming in
        const same = found.filter(i => Math.hypot(spot(i).x - spot(found[0]).x, spot(i).y - spot(found[0]).y) < 4);
        if (same.length == 1) return openIncident(found[0].slug)();
        const list = h("div", { class: "choose" }, h("div", { class: "eyebrow" }, `${same.length} incidents here`),
            same.map(i => h("button", { onclick: () => { chooser.remove(); openIncident(i.slug)(); } }, i.title)));
        chooser = new maplibregl.Popup({ offset: 14, maxWidth: "320px" }).setLngLat([found[0].place.lon, found[0].place.lat]).setDOMContent(list).addTo(map);
    });

    try {
        map.setStyle(await mapStyle(SITE.map), { diff: false });
    } catch {
        addDots();
    }
};

let lastShown = "";
const drawMap = () => {
    if (!mapReady) return;
    if (shownOnMap !== results) {
        map.getSource("incidents").setData(points(results));
        shownOnMap = results;
    }
    map.setFilter("halo", ["==", ["get", "slug"], state.slug || ""]);
    // Also when coming back to the map with an incident already open
    const shown = `${state.view} ${state.slug}`;
    if (shown != lastShown) {
        lastShown = shown;
        const incident = bySlug.get(state.slug);
        hoverPopup?.remove();
        if (incident?.place && state.view == "map") {
            // Only move if the panel or the edge would hide it
            const { x, y } = map.project([incident.place.lon, incident.place.lat]);
            const { clientWidth: w, clientHeight: tall } = el.map;
            if (x < 60 || y < 130 || y > tall - 60 || x > w - 60 - (phone.matches ? 0 : PANEL_WIDTH))
                map.easeTo({ center: [incident.place.lon, incident.place.lat], offset: phone.matches ? [0, 0] : [-PANEL_WIDTH / 2, 0], duration: calm.matches ? 0 : 700 });
        }
    }
};

// -------------------------------------------------------------------- Rendering

let last = {};
const render = () => {
    const query = JSON.stringify([state.q, state.from, state.to, Object.entries(state.picked).map(([i, v]) => [i, ...v]), state.sort, state.down]);
    const changed = query != last.query;
    if (changed) results = sorted(all.filter(i => matches(i)));

    document.body.dataset.view = state.intro ? "intro" : state.view;
    document.body.classList.toggle("open", Boolean(state.slug));
    document.body.classList.toggle("empty", !results.length && !state.intro);
    const incident = bySlug.get(state.slug);
    document.title = incident ? `${incident.title} | ${SITE.name}` : SITE.name;
    if (el.search.value != state.q) el.search.value = state.q;
    for (const b of el.switch.children) b.setAttribute("aria-pressed", String(b.dataset.view == state.view));

    const off = state.view == "map" ? results.filter(i => !i.place).length : 0;
    el.count.replaceChildren(plural(results.length, "incident"), ...(off ? [h("span", {}, `${off.toLocaleString()} not on the map`)] : []));

    const view = state.intro ? "intro" : state.view;
    if (changed || view != last.view) {
        if (view == "cards") el.cardList.set(results);
        if (view == "table") { drawHead(); el.rowList.set(results); }
        if (view == "map" && phone.matches) el.stripList.set(results);
        if (changed && last.query) for (const s of [el.cardsScroll, el.tableScroll]) s.scrollTop = 0;
    }
    if (state.slug != last.slug || (changed && state.slug)) {
        drawPanel();
        if (state.slug && state.slug != last.slug) { el.panel.querySelector(".body").scrollTop = 0; if (last.query) el.panel.focus({ preventScroll: true }); }
        if (!state.slug && last.slug) document.querySelector(`.scroll [data-slug="${CSS.escape(last.slug)}"]`)?.focus({ preventScroll: true });
    }
    if (state.slug && (view == "cards" || view == "table") && (state.slug != last.slug || view != last.view)) {
        (view == "cards" ? el.cardList : el.rowList).reach(state.slug);
        const selected = (view == "cards" ? el.cards : el.rows).querySelector(`[data-slug="${CSS.escape(state.slug)}"]`);
        // Once the panel is in, because it changes how the cards are laid out
        const reveal = () => selected?.scrollIntoView({ block: "nearest", behavior: calm.matches ? "auto" : "smooth" });
        last.slug || calm.matches ? reveal() : setTimeout(reveal, 320);
    }
    markSelected();
    renderFilters();
    drawMap();
    if (map && last.view && (last.view == "intro") != (view == "intro") && ["intro", "map"].includes(view)) refitAfterMove();
    last = { query, view, slug: state.slug };
};

// The intro's map grows into the full map, so it is the same map throughout
const refitAfterMove = () => {
    const finish = () => { map.resize(); state.slug || fit(results); };
    calm.matches || phone.matches ? requestAnimationFrame(finish) : setTimeout(finish, 520);
};

const drawHead = () => {
    const cell = (key, label) => {
        const on = state.sort === key;
        return h("button", { class: "eyebrow muted", "aria-pressed": String(on), onclick: () => { go({ sort: key, down: on ? !state.down : false }, { replace: true }); drawHead(); } },
            h("span", {}, label), on && icon(state.down ? "down" : "up", 12, 2));
    };
    el.tableHead.replaceChildren(cell("title", "Incident"), ...COLUMNS.map(i => cell(i, SITE.fields[i].label)));
};

const start = () => {
    readAddress();
    buildPage();
    render();
    buildMap();

    window.addEventListener("popstate", () => { readAddress(); render(); });
    let width = innerWidth;
    window.addEventListener("resize", () => { if (innerWidth != width) { width = innerWidth; renderFilters(); if (state.view == "map" && phone.matches) el.stripList.set(results); } });
    new ResizeObserver(() => openMenu || renderFilters()).observe(el.bar);
    // Clicking away from a menu only closes it, and doesn't also open what is underneath
    let closing = false;
    document.addEventListener("pointerdown", e => {
        closing = Boolean(openMenu) && !e.target.closest(".filters, .search, .switch");
        if (openMenu && !e.target.closest(".filters")) { openMenu = null; renderFilters(); }
    }, true);
    document.addEventListener("click", e => { if (closing) { e.preventDefault(); e.stopPropagation(); closing = false; } }, true);
    document.addEventListener("keydown", e => {
        if (document.querySelector("dialog[open]") || e.metaKey || e.ctrlKey || e.altKey) return;
        if (e.key == "Escape") {
            if (openMenu) { openMenu = null; renderFilters(); } else if (state.slug) close();
        } else if (state.slug && !e.target.closest("input, video, audio, .maplibregl-map, .thumbs")) {
            if (e.key == "ArrowLeft") step(-1);
            if (e.key == "ArrowRight") step(1);
        }
    });
};

start();
