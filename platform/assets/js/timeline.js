// Client-side behavior of the timeline view (see `timeline_components.ex` for the markup).
//
// - `TimelineChart` turns the bar chart above the feed into a date filter. It holds no filter state:
//   it sends the chosen dates to the server, which writes them to the same search parameters as the
//   "Date" filter and re-renders both.
// - The `Timeline` hook keeps the map in step with the feed as it scrolls.

import maplibregl from "maplibre-gl";
import { incidentPopupHTML } from "./incident_popup";

export const TimelineChart = {
    mounted() {
        this.dragStart = null;

        this.el.addEventListener("pointerdown", (event) => {
            if (event.button !== 0 || !event.isPrimary) {
                return;
            }
            event.preventDefault();
            this.el.setPointerCapture(event.pointerId);
            this.dragStart = this.barAt(event);
            this.preview(this.dragStart, this.dragStart);
        });

        this.el.addEventListener("pointermove", (event) => {
            let bar = this.barAt(event);
            this.preview(this.dragStart ?? bar, bar, this.dragStart !== null);
        });

        this.el.addEventListener("pointerup", (event) => {
            if (this.dragStart === null) {
                return;
            }
            let [first, last] = this.ordered(this.dragStart, this.barAt(event));
            this.dragStart = null;

            let min = first.dataset.first, max = last.dataset.last;
            if (min === this.el.dataset.min && max === this.el.dataset.max) {
                // Choosing what is already selected clears the selection
                min = max = "";
            }
            this.pushEvent("filter_dates", { min, max }, () => this.clearPreview());
        });

        this.el.addEventListener("pointercancel", () => this.clearPreview());
        this.el.addEventListener("pointerleave", () => {
            if (this.dragStart === null) {
                this.clearPreview();
            }
        });
        this.onKeydown = (event) => {
            if (event.key === "Escape" && this.dragStart !== null) {
                this.clearPreview();
            }
        };
        window.addEventListener("keydown", this.onKeydown);
    },

    destroyed() {
        window.removeEventListener("keydown", this.onKeydown);
    },

    // The bar under the pointer, or the nearest one if the pointer is outside of the chart
    barAt(event) {
        let bars = Array.from(this.el.querySelectorAll("[data-timeline-bar]"));
        return bars.find(bar => event.clientX < bar.getBoundingClientRect().right) || bars[bars.length - 1];
    },

    ordered(a, b) {
        return a.dataset.first <= b.dataset.first ? [a, b] : [b, a];
    },

    preview(a, b, isDragging = true) {
        let [first, last] = this.ordered(a, b);
        let chart = this.el.getBoundingClientRect();
        let left = first.getBoundingClientRect().left - chart.left;
        let right = last.getBoundingClientRect().right - chart.left;

        let band = this.el.querySelector("[data-timeline-preview]");
        band.style.left = `${left}px`;
        band.style.width = `${right - left}px`;
        band.classList.remove("hidden");
        band.classList.toggle("bg-urge-500/20", isDragging);
        band.classList.toggle("bg-neutral-500/10", !isDragging);

        let count = 0;
        let current = first;
        while (current) {
            count += parseInt(current.dataset.count || "0");
            if (current === last) {
                break;
            }
            current = current.nextElementSibling;
        }

        let tip = this.el.querySelector("[data-timeline-tip]");
        let dates = first === last ? first.dataset.label : `${first.dataset.label} – ${last.dataset.label}`;
        tip.textContent = `${dates} · ${count} incident${count === 1 ? "" : "s"}`;
        tip.classList.remove("hidden");
        let center = (left + right) / 2 - tip.offsetWidth / 2;
        tip.style.left = `${Math.max(0, Math.min(chart.width - tip.offsetWidth, center))}px`;
    },

    clearPreview() {
        this.dragStart = null;
        this.el.querySelector("[data-timeline-preview]").classList.add("hidden");
        this.el.querySelector("[data-timeline-tip]").classList.add("hidden");
    }
}

// Beyond this many incidents in one day, the rest are drawn as simple dots that don't react to hovering
const MAX_PINS = 200;

const DOTS = "timeline-dots";

export function createTimelineHook(defaultStyle, satelliteStyle) {
    return {
        mounted() {
            this.feed = this.el.querySelector("[data-timeline-feed]");
            this.markers = new Map(); // From incident slug to its pin
            this.popup = null;
            this.popupTimer = null;
            this.readIncidents();

            let style = defaultStyle;
            this.map = new maplibregl.Map({
                container: this.el.querySelector("[data-timeline-map]"),
                style: style,
                center: [35, 35],
                zoom: 3
            });
            this.showOnMap(this.incidents, { animate: false });

            // Changing the style removes everything we've added to the map, so this also runs then
            this.map.on("style.load", () => this.addDotsLayer());
            this.map.on("click", DOTS, (event) => {
                let feature = event.features[0];
                this.openPopup(feature.properties.slug, feature.geometry.coordinates);
            });
            this.map.on("mouseenter", DOTS, () => { this.map.getCanvas().style.cursor = "pointer"; });
            this.map.on("mouseleave", DOTS, () => { this.map.getCanvas().style.cursor = ""; });

            this.el.querySelector("[data-timeline-style-toggle]").addEventListener("click", () => {
                style = style === defaultStyle ? satelliteStyle : defaultStyle;
                this.map.setStyle(style, { diff: false });
            });

            let isQueued = false;
            this.feed.addEventListener("scroll", () => {
                if (!isQueued) {
                    isQueued = true;
                    requestAnimationFrame(() => {
                        isQueued = false;
                        if (this.feed.matches(":hover")) {
                            // The highlighted row has moved out from under the mouse
                            this.highlight(null);
                        }
                        this.setActiveDay(this.dayInView());
                    });
                }
            });

            // Browsers also send these when content scrolls beneath a resting mouse. Ignore those, or
            // else the row under the mouse and the scroll position would compete over the active day.
            let mouse = "";
            this.feed.addEventListener("mousemove", (event) => {
                let position = `${event.clientX},${event.clientY}`;
                if (position === mouse) {
                    return;
                }
                mouse = position;

                let row = event.target.closest("[data-timeline-row]");
                if (row) {
                    this.setActiveDay(row.closest("[data-timeline-day]").dataset.timelineDay);
                }
                this.highlight(row?.dataset.timelineRow);
            });
            this.feed.addEventListener("mouseleave", () => this.highlight(null));

            // "No date yet" may point to the page we're already on, so scroll once navigation is over
            this.onUndatedClick = (event) => {
                if (event.target.closest("[data-timeline-undated-link]")) {
                    window.addEventListener("phx:page-loading-stop", () => {
                        let day = this.feed.querySelector("[data-timeline-day='']");
                        if (day) {
                            this.feed.scrollTop += day.getBoundingClientRect().top - this.feed.getBoundingClientRect().top;
                        }
                    }, { once: true });
                }
            };
            document.addEventListener("click", this.onUndatedClick);

            this.setActiveDay(this.dayInView());
        },

        updated() {
            let previousData = this.data;
            let previousPage = this.page;
            this.readIncidents();

            if (this.data !== previousData || this.page !== previousPage) {
                this.feed.scrollTop = 0;
            }
            if (this.data !== previousData) {
                this.showOnMap(this.incidents);
            }

            // Re-rendering clears the attributes that mark the active day, so always reapply them
            this.setActiveDay(this.dayInView(), { force: true });
        },

        destroyed() {
            clearTimeout(this.popupTimer);
            document.removeEventListener("click", this.onUndatedClick);
            this.map.remove();
        },

        readIncidents() {
            this.data = this.el.querySelector("[data-timeline-incidents]").dataset.timelineIncidents;
            this.page = this.el.dataset.page;
            this.incidents = JSON.parse(this.data);
        },

        // The date of the day being read: the last one to have reached the top of the feed. Days near
        // the end can't scroll that far, so the cutoff moves down over the feed's final screenful.
        dayInView() {
            let days = Array.from(this.feed.querySelectorAll("[data-timeline-day]"));
            if (days.length === 0) {
                return null;
            }
            let height = this.feed.clientHeight;
            let scrollable = this.feed.scrollHeight - height;
            let remaining = scrollable - this.feed.scrollTop;
            let cutoff = this.feed.getBoundingClientRect().top + 8;
            if (scrollable > 0) {
                let zone = Math.min(height, scrollable);
                cutoff += Math.max(0, 1 - remaining / zone) * (height - 8);
            }
            let reached = days.filter(day => day.getBoundingClientRect().top <= cutoff);
            return (reached[reached.length - 1] || days[0]).dataset.timelineDay;
        },

        // `date` is an ISO date, "" for incidents without a date, or null if there are no incidents
        setActiveDay(date, { force = false } = {}) {
            if (date === this.activeDay && !force) {
                return;
            }
            let isNewDay = date !== this.activeDay;
            this.activeDay = date;

            this.feed.querySelectorAll("[data-timeline-day]").forEach(day => {
                day.toggleAttribute("data-active", day.dataset.timelineDay === date);
            });

            let incidents = this.incidents.filter(incident => incident.date === date);
            let located = incidents.filter(incident => incident.lat !== null);

            let label = this.el.querySelector("[data-timeline-map-label]");
            label.textContent = this.feed.querySelector("[data-timeline-day][data-active]")?.dataset.label || "";
            this.el.querySelector("[data-timeline-map-count]").textContent =
                date === null ? "No incidents" : `${located.length} of ${incidents.length} on the map`;

            this.closePopup();
            this.markers.forEach(marker => marker.remove());
            this.markers.clear();
            located.slice(0, MAX_PINS).forEach(incident => this.addPin(incident));
            this.updateDots();
            this.highlight(isNewDay ? null : this.highlighted);

            // Leave the map where the reader put it, unless that would hide part of the day
            if (isNewDay && located.some(incident => !this.map.getBounds().contains([incident.lon, incident.lat]))) {
                this.showOnMap(located);
            }
        },

        addPin(incident) {
            // MapLibre positions the outer element, so any styling that moves the pin goes on the inner one
            let element = document.createElement("div");
            element.dataset.timelinePin = incident.slug;
            // Larger than the dot itself, to make it easier to hit
            element.className = "group h-6 w-6 flex items-center justify-center cursor-pointer hover:z-10 data-[highlighted]:z-10";
            let pin = document.createElement("div");
            pin.className = "h-4 w-4 rounded-full border-2 border-white shadow transition-transform group-hover:scale-150 group-data-[highlighted]:scale-150";
            pin.style.backgroundColor = incident.color;
            element.appendChild(pin);
            if (incident.time) {
                let time = document.createElement("div");
                time.className = "hidden group-hover:block group-data-[highlighted]:block absolute top-full mt-0.5 left-1/2 -translate-x-1/2 pointer-events-none rounded bg-gray-900 text-white text-xs font-mono px-1.5 py-0.5";
                time.textContent = incident.time;
                element.appendChild(time);
            }

            element.addEventListener("mouseenter", () => {
                this.highlight(incident.slug);
                // Passing over a pin shouldn't load its card
                clearTimeout(this.popupTimer);
                this.popupTimer = setTimeout(() => this.openPopup(incident.slug, [incident.lon, incident.lat]), 200);
            });
            element.addEventListener("mouseleave", () => {
                clearTimeout(this.popupTimer);
                this.highlight(null);
            });
            element.addEventListener("click", (event) => {
                // Otherwise the map would close the popup
                event.stopPropagation();
                this.openPopup(incident.slug, [incident.lon, incident.lat]);
                this.feed.querySelector(`[data-timeline-row="${incident.slug}"]`)
                    ?.scrollIntoView({ block: "nearest", behavior: "smooth" });
            });

            let marker = new maplibregl.Marker({ element })
                .setLngLat([incident.lon, incident.lat])
                .addTo(this.map);
            this.markers.set(incident.slug, marker);
        },

        highlight(slug) {
            this.highlighted = slug;
            this.el.querySelectorAll("[data-timeline-row], [data-timeline-pin]").forEach(element => {
                let isMatch = !!slug && (element.dataset.timelineRow || element.dataset.timelinePin) === slug;
                element.toggleAttribute("data-highlighted", isMatch);
            });
        },

        openPopup(slug, coordinates) {
            if (this.popup?.isOpen() && this.popup.slug === slug) {
                return;
            }
            this.closePopup();
            this.popup = new maplibregl.Popup({ closeButton: false, offset: 14 })
                .setLngLat(coordinates)
                .setHTML(incidentPopupHTML(slug))
                .setMaxWidth("600px")
                .addTo(this.map);
            this.popup.slug = slug;
        },

        closePopup() {
            clearTimeout(this.popupTimer);
            this.popup?.remove();
            this.popup = null;
        },

        // Faint dots for everything that happened before the active day (for undated incidents, that's
        // everything with a date), plus any incidents of the active day that didn't get a pin
        dots() {
            return {
                type: "FeatureCollection",
                features: this.incidents
                    .filter(incident => incident.lat !== null && this.activeDay !== null)
                    .filter(incident => incident.date === this.activeDay
                        ? !this.markers.has(incident.slug)
                        : incident.date !== "" && (this.activeDay === "" || incident.date < this.activeDay))
                    .map(incident => ({
                        type: "Feature",
                        properties: { slug: incident.slug, color: incident.color, active: incident.date === this.activeDay },
                        geometry: { type: "Point", coordinates: [incident.lon, incident.lat] }
                    }))
            };
        },

        addDotsLayer() {
            this.map.addSource(DOTS, { type: "geojson", data: this.dots() });
            this.map.addLayer({
                id: DOTS,
                type: "circle",
                source: DOTS,
                paint: {
                    "circle-radius": ["case", ["get", "active"], 6, 4],
                    "circle-color": ["case", ["get", "active"], ["get", "color"], "#6b7280"],
                    "circle-opacity": ["case", ["get", "active"], 0.9, 0.45],
                    "circle-stroke-color": "#ffffff",
                    "circle-stroke-width": 1
                }
            });
        },

        updateDots() {
            // The layer doesn't exist until the style has loaded, at which point it's added with current data
            this.map.getSource(DOTS)?.setData(this.dots());
        },

        showOnMap(incidents, { animate = true } = {}) {
            let bounds = new maplibregl.LngLatBounds();
            incidents.filter(incident => incident.lat !== null)
                .forEach(incident => bounds.extend([incident.lon, incident.lat]));
            if (!bounds.isEmpty()) {
                this.map.fitBounds(bounds, { padding: 60, maxZoom: 11, animate: animate });
            }
        }
    };
}
