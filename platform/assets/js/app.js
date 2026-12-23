// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
import Sortable from 'sortablejs';
import TomSelect from "../node_modules/tom-select/dist/js/tom-select.complete"
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix"
import { LiveSocket } from "phoenix_live_view"
import topbar from "../vendor/topbar"
import Alpine from 'alpinejs'
import tippy from 'tippy.js';
import Mark from 'mark.js';
import { loadBundle } from "./load_bundle";
import { InfiniteScroll } from "./infinite_scroll";
import { setupTextboxInteractivity } from "./textbox_interactivity";
import { initialize as initializeKeyboardFormSubmits } from "./keyboard_form_submit";
import { initialize as initializeFormUnloadWarning } from "./form_warnings";

let Hooks = {};
Hooks.Modal = {
    mounted() {
        window.addEventListener("modal:close", (event) => {
            this.pushEventTo(event.detail.elem, "close_modal", {});
        })
    }
}
Hooks.CanTriggerLiveViewEvent = {
    mounted() {
        this.el.addEventListener("platform:liveview_event", e => {
            this.pushEventTo(this.el, e.detail.event, e.detail.payload || {});
        }
        )
    }
};
Hooks.GlobalSearch = {
    // The search results are only loaded once the search dialog is opened
    load() {
        this.pushEventTo(this.el, "open", {});
    },
    loadIfOpen() {
        if (this.el.hasAttribute("data-open")) {
            this.load();
        }
    },
    mounted() {
        this.el.addEventListener("globalsearch:open", () => this.load());
        this.loadIfOpen(); // It might have been opened before we were connected
    },
    reconnected() {
        this.loadIfOpen();
    }
}
Hooks.EditableTable = {
    // Opens the editor when a value is clicked. The incident table has thousands of values, so we work out
    // which one was clicked from its row and column, rather than have every one of them specify it.
    mounted() {
        this.el.addEventListener("click", event => {
            const cell = event.target.closest("td");
            const mediaId = cell?.parentElement.dataset.mediaId;
            const attribute = cell?.closest("table").tHead.rows[0].cells[cell.cellIndex]?.dataset.attribute;
            if (mediaId && attribute) {
                this.pushEvent("edit_attribute", { attribute, "media-id": mediaId });
            }
        });
    }
}
Hooks.LoadMoreOnScroll = {
    // Loads more items shortly before the user reaches the end of the list. The button remains usable, in
    // case nothing new could be loaded.
    check() {
        if (this.loading || !this.el.isConnected) return;
        if (this.el.getBoundingClientRect().top > window.innerHeight * 2) return;

        const count = () => document.getElementById(this.el.dataset.list)?.childElementCount || 0;
        const before = count();
        this.loading = true;
        this.pushEventTo(this.el, "load_more", {}, () => {
            // Wait until the new items have been added to the page
            requestAnimationFrame(() => {
                this.loading = false;
                if (count() > before) this.check();
            });
        });
    },
    mounted() {
        this.observer = new IntersectionObserver(
            entries => { if (entries.some(e => e.isIntersecting)) this.check(); },
            { rootMargin: "0px 0px 100% 0px" }
        );
        this.observer.observe(this.el);
    },
    reconnected() {
        this.loading = false;
    },
    destroyed() {
        this.observer.disconnect();
    }
}
Hooks.ScrollToTop = {
    mounted() {
        this.el.addEventListener("click", e => {
            window.scrollToTop()
        })
    }
}
Hooks.InfiniteScroll = InfiniteScroll;
Hooks.Sortable = {
    mounted() {
        // To use the sorter, create an element with `data-list_id` and
        // `data-list_group`; then add a `data-sortable-id` to each of the things
        // that you want to be draggable.
        let sorter = new Sortable(this.el, {
            animation: 150,
            delay: 100,
            handle: ".handle",
            sort: this.el.getAttribute("data-sortable") !== "false",
            dragClass: "drag-item",
            ghostClass: "drag-ghost",
            group: this.el.getAttribute("data-list_group"),
            forceFallback: true,
            onEnd: e => {
                // Determine the new ordering of all elements in the group
                let groupId = e.item.parentElement.dataset["list_id"];
                let newOrderingElements = e.item.parentElement.querySelectorAll(":scope > [data-sortable-id]")
                let newOrdering = Array.from(newOrderingElements).map((elem) => elem.dataset.sortableId);
                let params = { old: e.oldIndex, new: e.newIndex, id: e.item.dataset["sortableId"], ordering: newOrdering, group: groupId }
                this.pushEventTo(this.el, "reposition", params)
            },
            onMove(e) {
                return !e.related.hasAttribute("data-sortable-fixed")
            }
        })
    }
}

// Used by the pagination button to scroll back up to the top of the page.
window.scrollToTop = () => {
    for (let elem of document.querySelectorAll(".top-scroll-anchor")) {
        elem.scrollIntoView({ behavior: "smooth", block: "start", inline: "nearest" })
    }
    window.scrollTo(0, 0);
}

// Used by modals and the table view to compute offsets. Measuring forces the browser to lay out the
// entire page, which is slow for large tables, so we only measure again if the window is resized.
// Alpine uses this as soon as it starts, so it must be defined before then.
let _scrollbarWidth = null;
window.addEventListener("resize", () => { _scrollbarWidth = null; });
window.getScrollbarWidth = () => {
    if (_scrollbarWidth !== null) {
        return _scrollbarWidth;
    }

    // Creating a temporary div with scroll
    let outer = document.createElement("div");
    outer.style.visibility = "hidden";
    outer.style.overflow = "scroll";
    document.body.appendChild(outer);

    // Creating a child div
    let inner = document.createElement("div");
    outer.appendChild(inner);

    // Calculating scrollbar width
    _scrollbarWidth = (outer.offsetWidth - inner.offsetWidth);

    // Removing the divs
    outer.parentNode.removeChild(outer);

    return _scrollbarWidth;
}

// Starts a download without navigating, since that would disconnect us from the server
window.addEventListener("phx:download", event => {
    const link = document.createElement("a");
    link.href = event.detail.url;
    link.download = "";
    link.click();
});

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content");
let liveSocket = new LiveSocket("/live", Socket, {
    dom: {
        onBeforeElUpdated(from, to) {
            if (from._x_dataStack) {
                window.Alpine.clone(from, to);
            }
            if (from._tippy) {
                from._tippy.destroy();
            }
            if (["DIALOG", "DETAILS"].indexOf(from.tagName) >= 0) {
                Array.from(from.attributes).forEach(attr => {
                    to.setAttribute(attr.name, attr.value)
                })
            }
        },
    },
    params: { _csrf_token: csrfToken },
    hooks: Hooks,
    metadata: {
        keydown: (event, _element) => {
            return {
                ctrlKey: event.ctrlKey,
                metaKey: event.metaKey,
                shiftKey: event.shiftKey
            }
        }
    }
})

// Setup textboxes
setupTextboxInteractivity();

/**
 * https://stackoverflow.com/questions/494143/creating-a-new-dom-element-from-an-html-string-using-built-in-dom-methods-or-pro
 * 
 * @param {String} HTML representing a single element
 * @return {Element}
 */
function htmlToElement(html) {
    var template = document.createElement('template');
    html = html.trim(); // Never return a text node of whitespace as the result
    template.innerHTML = html;
    return template.content.firstChild;
}

// Show progress bar on live navigation and form submits
topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" })
window.addEventListener("phx:page-loading-start", () => topbar.show())
window.addEventListener("phx:page-loading-stop", () => topbar.hide())
window.addEventListener("atlos:updating", () => topbar.show())
window.addEventListener("phx:update", () => topbar.hide())
window.topbar = topbar;

// Setup Alpine
window.Alpine = Alpine
Alpine.start()

// connect if there are any LiveViews on the page
if (document.querySelectorAll("meta[name=\"no-livesocket\"][content=\"true\"]").length === 0) {
    liveSocket.connect()
}

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

let lockIcon = `<svg xmlns="http://www.w3.org/2000/svg" class="h-4 w-4 m-px mb-1 inline" viewBox="0 0 20 20" fill="currentColor">
<path fill-rule="evenodd" d="M5 9V7a5 5 0 0110 0v2a2 2 0 012 2v5a2 2 0 01-2 2H5a2 2 0 01-2-2v-5a2 2 0 012-2zm8-2v2H7V7a3 3 0 016 0z" clip-rule="evenodd" />
</svg>`;

// Logic specifically for the <.popover> component
function initializePopovers() {
    document.querySelectorAll("[data-popover]").forEach(s => {
        if (s._tippy) {
            return;
        }
        tippy(s, {
            interactive: true,
            allowHTML: true,
            content: "",
            onShow(ref) {
                // Replace `dynamic` tags with their desired elements; this is to prevent things from being
                // loaded and rendered until we want to show the popover. We can't use <template>
                // tags because Phoenix won't update those.
                let content = ref.reference.querySelector("section[role=\"popover\"]");
                for (let elem of content.querySelectorAll("dynamic")) {
                    if (elem.hasAttribute("populated")) {
                        continue;
                    }
                    let newNode = document.createElement(elem.getAttribute("tag"));
                    for (let attr of elem.attributes) {
                        newNode.setAttribute(attr.name, attr.value);
                    }
                    elem.parentElement.appendChild(newNode)
                    elem.setAttribute("populated", "true");
                }
                ref.setContent(content.innerHTML);
            },
            theme: "light",
            delay: [250, 0],
            appendTo: document.querySelector("#tooltips")
        });
    })

    document.querySelectorAll("[data-tooltip]:not(.tooltip-initialized)").forEach(s => {
        if (s._tippy) {
            return;
        }

        tippy(s, {
            allowHTML: true,
            content: s.getAttribute("data-tooltip"),
            delay: [250, 0],
            appendTo: document.querySelector("#tooltips")
        });
    });
}

function triggerSubmitEvent(element) {
    element.dispatchEvent(new Event("submit", { bubbles: true }));
    topbar.show();
}
window.triggerSubmitEvent = triggerSubmitEvent;

function initializeSmartSelects() {
    // Make smart-selects interactive
    document.querySelectorAll("select:not(.ts-ignore *)").forEach(s => {
        if (s.tomselect) {
            return;
        }

        let prompt = "Select...";
        if (s.hasAttribute("multiple")) {
            prompt = "Select all that apply..."
        }
        let descriptions = JSON.parse(s.getAttribute("data-descriptions")) || {};
        let privileged = JSON.parse(s.getAttribute("data-privileged")) || [];
        let required = JSON.parse(s.getAttribute("data-required")) || [];

        let x = new TomSelect(`#${s.id}`, {
            maxOptions: null,
            placeholder: prompt,
            allowEmptyOption: true,
            hideSelected: false,
            hidePlaceholder: true,
            create: s.hasAttribute("data-allow-user-defined-options"),
            closeAfterSelect: !s.hasAttribute("multiple"),
            onItemAdd(_a, _b) {
                x.control_input.value = "";
            },
            plugins: s.hasAttribute("multiple") ? [
                "remove_button", "checkbox_options"
            ] : [],
            render: {
                option: function (data, escape) {
                    var desc = descriptions[data.value] || "";
                    if (desc.length != 0) {
                        desc = "— " + desc;
                    }
                    let requiresPrivilege = privileged.indexOf(data.text) >= 0;

                    let name = data.text == "[Unset]" ? "None" : data.text;

                    return '<div class="flex"><div><span>' + escape(name) + '</span><span class="text-gray-400">' + (requiresPrivilege ? lockIcon : '') + '&nbsp;' + escape(desc) + '</span></div></div>';
                },
            },
            onItemRemove(item) {
                if (required.indexOf(item) >= 0) {
                    alert(`You cannot remove ${item}; it is required.`);
                    // Add it back
                    x.addItem(item);
                }
            }
        });
        x.control_input.setAttribute("phx-debounce", "blur");
        x.control_input.setAttribute("phx-update", "ignore");
    });
}

let _searchHighlighter = null;
function applySearchHighlighting() {
    setTimeout(() => {
        if (_searchHighlighter !== null) {
            _searchHighlighter.unmark();
        }
        let query = new URLSearchParams(window.location.search).get("query");
        if (query !== null) {
            _searchHighlighter = new Mark(document.querySelectorAll(".search-highlighting"), { accuracy: "exactly" });
            _searchHighlighter.mark(query)
        }
    }, 25);
}

function applyVegaCharts() {
    document.querySelectorAll("[data-vega]").forEach((elem) => {
        let spec = elem.getAttribute("data-vega");
        if (elem._vegaSpec === spec && elem.firstElementChild !== null) {
            return; // Already showing this chart
        }
        elem._vegaSpec = spec;
        loadBundle("charts").then(({ vegaEmbed }) => {
            if (elem.isConnected && elem._vegaSpec === spec) {
                vegaEmbed(elem, JSON.parse(spec), { actions: false });
            }
        });
    })
}

function initializeMaps() {
    if (document.querySelector("map-pin, map-events") !== null) {
        loadBundle("map").then(({ initializeMaps }) => initializeMaps());
    }
}

function debounce(func, timeout = 25) {
    let timer;
    return (...args) => {
        clearTimeout(timer);
        timer = setTimeout(() => { func.apply(this, args); }, timeout);
    };
}

window.stopBodyScroll = () => {
    const scrollbarWidth = getScrollbarWidth();

    // Add padding to compensate for the removed scrollbar
    document.body.style.paddingRight = scrollbarWidth + "px";
    document.body.classList.add("modal-open");
}

window.resumeBodyScroll = () => {
    // Reset padding and overflow
    document.body.style.paddingRight = "";
    document.body.classList.remove("modal-open");
}

window.updateBodyScrollStatus = () => {
    // If any elements exist with `data-blocks-body-scroll="true"`, then stop
    // body scrolling; otherwise, resume it.

    let modals = document.querySelectorAll("[data-blocks-body-scroll='true']");
    let visibleModals = Array.from(modals).filter((elem) => {
        return !!(elem.offsetWidth || elem.offsetHeight || elem.getClientRects().length);
    });
    if (visibleModals.length > 0) {
        stopBodyScroll();
    } else {
        resumeBodyScroll();
    }
}

// Override default data-confirm behavior
document.body.addEventListener('phoenix.link.click', function (e) {
    // Prevent default implementation
    e.stopPropagation();
    // Introduce alternative implementation
    var message = e.target.getAttribute("data-confirm");
    if (!message) { return true; }
    var response = confirm(message);
    if (response) {
        e.target.dispatchEvent(new Event("confirmed", { bubbles: true }))
    } else {
        e.preventDefault();
    }
}, false);

// Used to centralize modal closing logic. See Hooks.Modal for core logic.
window.closeModal = debounce(() => {
    // Find the target, if possible.
    let parentModal = document.querySelector("[data-is-modal]");

    if ((parentModal && !document.elementContainsActiveUnsavedForms(parentModal)) || confirm("Are you sure you want to exit? Any unsaved changes will be lost.")) {
        let event = new CustomEvent("modal:close", { detail: { elem: parentModal } });
        window.dispatchEvent(event);
    }
});

window.toggleClass = (id, classname) => {
    let elem = document.getElementById(id);
    elem.classList.toggle(classname);
}

// Scroll to the hash position, if possible
function scrollToHashPosition() {
    try {
        if (window.location.hash) {
            let elem = document.querySelectorAll(window.location.hash);
            if (elem.length > 0) {
                elem[0].scrollIntoView();
                elem[0].focus();
            }
        }
    } catch (e) { }
}

document.addEventListener("modal-open", () => { window.stopBodyScroll(); });
document.addEventListener("modal-close", () => { window.resumeBodyScroll(); });

window.addEventListener("load", scrollToHashPosition);
document.addEventListener("hashchange", scrollToHashPosition);

document.addEventListener("phx:update", initializeSmartSelects);
window.addEventListener("load", initializeSmartSelects);

document.addEventListener("phx:update", window.updateBodyScrollStatus);
window.addEventListener("load", window.updateBodyScrollStatus);

document.addEventListener("phx:update", initializeMaps);
window.addEventListener("load", initializeMaps);

document.addEventListener("phx:update", initializePopovers);
window.addEventListener("load", initializePopovers);

document.addEventListener("phx:update", applySearchHighlighting);
window.addEventListener("load", applySearchHighlighting);

document.addEventListener("phx:update", applyVegaCharts);
window.addEventListener("load", applyVegaCharts);

// Used to initialize Highlight
window.addEventListener("load", () => {
    let highlightElem = document.querySelector("#highlight-script");
    if (highlightElem != null) {
        window.H.init(highlightElem.getAttribute("data-code"), { privacySetting: "strict", environment: highlightElem.getAttribute("data-environment"), version: highlightElem.getAttribute("data-version") })
    }
});

initializeKeyboardFormSubmits();
initializeFormUnloadWarning();

// Used to set the clipboard when copying hash information
window.setClipboard = (text) => {
    const type = "text/plain";
    const blob = new Blob([text], { type });
    const data = [new ClipboardItem({ [type]: blob })];

    navigator.clipboard.write(data).then(
        () => { },
        () => {
            alert("Unable to write to your clipboard.")
        }
    );
}
