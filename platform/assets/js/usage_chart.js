// Draws the chart on Adminland's usage pages and links it to the table beneath
// it: pointing at either highlights the same thing in both, and clicking a bar
// follows the matching row's link.
//
// The hook goes on an element with the data to draw in `data-chart` (see
// `UsageComponents.chart_data/4`). It contains the `[data-usage-plot]` to draw
// in and, optionally, rows with a `data-usage-row` key.

const HEIGHT = 300;
const MARGIN = { top: 8, right: 8, bottom: 28, left: 44 };

const SVG = "http://www.w3.org/2000/svg";

// Labels are written by users, so everything is built from nodes, not HTML.
function svgNode(tag, attributes, parent) {
    let node = document.createElementNS(SVG, tag);
    for (let [name, value] of Object.entries(attributes)) {
        node.setAttribute(name, value);
    }
    parent.appendChild(node);
    return node;
}

function text(content, attributes, parent) {
    svgNode("text", attributes, parent).textContent = content;
}

function htmlNode(tag, className, content, parent) {
    let node = document.createElement(tag);
    node.className = className;
    if (content !== null) {
        node.textContent = content;
    }
    parent.appendChild(node);
    return node;
}

// The top of the axis and the distance between its lines, both whole numbers
function axis(max) {
    let magnitude = 10 ** Math.floor(Math.log10(Math.max(max, 1)));
    let step = [0.2, 0.25, 0.5, 1, 2, 2.5]
        .map(factor => factor * magnitude)
        .find(step => step >= 1 && step % 1 === 0 && max / step <= 5) || magnitude;
    return { top: step * Math.max(Math.ceil(max / step), 1), step };
}

export const UsageChart = {
    mounted() {
        this.plot = this.el.querySelector("[data-usage-plot]");
        this.svg = this.plot.querySelector("svg");
        this.tip = this.plot.querySelector("div");

        this.plot.addEventListener("pointermove", event => this.onMove(event));
        this.plot.addEventListener("pointerleave", () => this.leave());
        this.svg.addEventListener("click", event => {
            let key = event.target.dataset.key;
            let row = key && this.row(key);
            if (this.data.drillable && row && row.querySelector("a")) {
                row.querySelector("a").click();
            }
        });

        // Not pointerover, since that also fires when the page changes beneath a
        // still pointer, and would highlight whatever happened to end up there
        this.el.addEventListener("pointermove", event => {
            let row = event.target.closest("[data-usage-row]");
            if (row) {
                this.highlight(row.dataset.usageRow);
            } else if (!this.plot.contains(event.target)) {
                this.highlight(null);
            }
        });
        this.el.addEventListener("pointerleave", () => this.highlight(null));

        this.width = null;
        this.observer = new ResizeObserver(() => {
            if (this.plot.clientWidth !== this.width) {
                this.draw(false);
            }
        });
        this.observer.observe(this.plot);
        this.load();
    },

    updated() {
        if (this.el.dataset.chart !== this.source) {
            this.load();
        }
    },

    destroyed() {
        this.observer.disconnect();
    },

    load() {
        this.source = this.el.dataset.chart;
        this.data = JSON.parse(this.source);
        this.leave();
        this.draw(true);
    },

    row(key) {
        return Array.from(this.el.querySelectorAll("[data-usage-row]")).find(row => row.dataset.usageRow === key);
    },

    draw(animate) {
        let { title, ticks, total, prior, series, drillable } = this.data;
        this.width = this.plot.clientWidth;
        this.highlighted = null;
        this.svg.replaceChildren();
        this.svg.setAttribute("viewBox", `0 0 ${this.width} ${HEIGHT}`);
        this.svg.setAttribute("aria-label", `Chart of ${title}`);

        if (!total.some(value => value > 0)) {
            this.geometry = null;
            let center = { x: this.width / 2, "text-anchor": "middle" };
            text("Nothing to show", { ...center, y: 140, "font-size": 16, "font-weight": 500, fill: "#111827" }, this.svg);
            text("Remove a filter or pick a longer time range.", { ...center, y: 164, "font-size": 14, fill: "#4b5563" }, this.svg);
            return;
        }

        let plotWidth = this.width - MARGIN.left - MARGIN.right;
        let plotHeight = HEIGHT - MARGIN.top - MARGIN.bottom;
        let { top, step } = axis(Math.max(...total, ...(prior || [])));
        let band = plotWidth / total.length;
        let pad = Math.min(6, band * 0.12);
        let x = i => MARGIN.left + i * band;
        let y = value => MARGIN.top + plotHeight * (1 - value / top);
        this.geometry = { band, pad, x, y };

        for (let value = 0; value <= top; value += step) {
            svgNode("line", { x1: MARGIN.left, x2: this.width - MARGIN.right, y1: y(value), y2: y(value), stroke: value ? "#f1f5f9" : "#d1d5db" }, this.svg);
            text(value.toLocaleString("en-US"), { x: MARGIN.left - 8, y: y(value) + 4, "text-anchor": "end", "font-size": 12, fill: "#6b7280" }, this.svg);
        }

        let every = Math.ceil(ticks.length / Math.max(1, Math.floor(plotWidth / 72)));
        for (let i = 0; i < ticks.length; i += every) {
            text(ticks[i], { x: x(i) + band / 2, y: HEIGHT - 8, "text-anchor": "middle", "font-size": 12, fill: "#6b7280" }, this.svg);
        }

        this.hover = svgNode("rect", { y: MARGIN.top, width: band, height: plotHeight, fill: "#f3f4f6", opacity: 0 }, this.svg);

        let bars = svgNode("g", {}, this.svg);
        total.forEach((_, i) => {
            let base = 0;
            series.forEach(({ key, color, values }) => {
                if (values[i] > 0) {
                    let bar = this.bar(i, base, values[i], color, bars);
                    bar.dataset.key = key;
                    bar.style.transition = "opacity 120ms";
                    if (drillable && this.row(key) && this.row(key).querySelector("a")) {
                        bar.style.cursor = "pointer";
                    }
                    base += values[i];
                }
            });
        });
        this.overlay = svgNode("g", { "pointer-events": "none" }, this.svg);

        if (prior) {
            let points = prior.map((value, i) => `${x(i) + band / 2},${y(value)}`).join(" ");
            let line = { fill: "none", points, "stroke-linejoin": "round", "pointer-events": "none" };
            svgNode("polyline", { ...line, stroke: "#fff", "stroke-opacity": 0.75, "stroke-width": 5 }, this.svg);
            svgNode("polyline", { ...line, stroke: "#4b5563", "stroke-width": 2, "stroke-dasharray": "4 3" }, this.svg);
        }

        if (animate && bars.animate && !window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
            bars.style.transformBox = "fill-box";
            bars.style.transformOrigin = "bottom";
            bars.animate([{ transform: "scaleY(0.86)", opacity: 0.2 }, { transform: "none", opacity: 1 }], { duration: 280, easing: "ease-out" });
        }
    },

    bar(i, base, value, fill, parent) {
        let { band, pad, x, y } = this.geometry;
        let height = y(base) - y(base + value);
        // The gap keeps neighbors in a stack apart without relying on color
        return svgNode("rect", {
            x: x(i) + pad, y: y(base + value), width: Math.max(1, band - 2 * pad), height: Math.max(1, height - 1.5), rx: 1.5, fill
        }, parent);
    },

    highlight(key) {
        if (key === this.highlighted) {
            return;
        }
        this.highlighted = key;

        for (let row of this.el.querySelectorAll("[data-usage-row]")) {
            row.classList.toggle("bg-urge-50", row.dataset.usageRow === key);
        }

        if (!this.geometry) {
            return;
        }
        let part = key !== null && this.data.parts[key];
        let known = this.data.series.some(series => series.key === key);
        for (let bar of this.svg.querySelectorAll("[data-key]")) {
            bar.style.opacity = part || (known && bar.dataset.key !== key) ? 0.22 : 1;
        }
        this.overlay.replaceChildren();
        if (part) {
            part.forEach((value, i) => value > 0 && this.bar(i, 0, value, "#1e40af", this.overlay));
        }
    },

    onMove(event) {
        if (!this.geometry || event.pointerType === "touch") {
            return;
        }
        let { band, x } = this.geometry;
        let i = Math.floor((event.clientX - this.svg.getBoundingClientRect().left - MARGIN.left) / band);
        if (i < 0 || i >= this.data.total.length) {
            this.leave();
            return;
        }

        let key = this.data.series.length > 1 && event.target.dataset.key || null;
        this.highlight(key);
        this.hover.setAttribute("x", x(i));
        this.hover.setAttribute("opacity", 1);
        this.fillTip(i, key);

        this.tip.hidden = false;
        let width = this.tip.offsetWidth;
        let left = x(i + 1) + 10;
        this.tip.style.left = `${Math.max(0, left + width > this.width ? x(i) - width - 10 : left)}px`;
        this.tip.style.top = `${MARGIN.top}px`;
    },

    fillTip(i, key) {
        let { names, total, prior, series } = this.data;
        this.tip.replaceChildren();

        let head = htmlNode("div", "font-medium flex justify-between gap-3", null, this.tip);
        htmlNode("span", "", names[i], head);
        htmlNode("span", "tabular-nums", total[i].toLocaleString("en-US"), head);

        if (series.length > 1) {
            let list = htmlNode("div", "mt-1.5", null, this.tip);
            // Top to bottom, like the stack
            for (let { key: seriesKey, label, color, values } of [...series].reverse()) {
                if (values[i] > 0) {
                    let line = htmlNode("div", `flex items-center gap-2 py-0.5 ${seriesKey === key ? "text-white font-medium" : "text-gray-300"}`, null, list);
                    htmlNode("span", "h-2 w-2 rounded-sm shrink-0", null, line).style.background = color;
                    htmlNode("span", "truncate", label, line);
                    htmlNode("span", "ml-auto tabular-nums", values[i].toLocaleString("en-US"), line);
                }
            }
        }

        if (prior) {
            let foot = htmlNode("div", "text-gray-400 mt-1.5 pt-1.5 border-t border-gray-700 flex justify-between", null, this.tip);
            htmlNode("span", "", "Previous period", foot);
            htmlNode("span", "tabular-nums", prior[i].toLocaleString("en-US"), foot);
        }
    },

    leave() {
        this.tip.hidden = true;
        if (this.hover) {
            this.hover.setAttribute("opacity", 0);
        }
        this.highlight(null);
    }
};
