// Maps and charts need libraries that are several times larger than the rest of our JavaScript, but
// most pages have neither. So they're built as separate bundles (see `config.exs`), which are loaded
// the first time that they're needed.
//
// The layout has a `<link data-bundle="...">` tag for each of the bundles' files, as only the server
// knows their full URLs (which change whenever their contents do).

let loading = {};

function loadFile(tag, attributes, link) {
    return new Promise((resolve, reject) => {
        let load = (url, onerror) => {
            let elem = Object.assign(document.createElement(tag), attributes(url));
            elem.onload = resolve;
            elem.onerror = () => { elem.remove(); onerror(); };
            document.head.appendChild(elem);
        };

        // If we've deployed a new version since this page was opened, the server might no longer have
        // the exact version that the page refers to; in that case, use the latest one.
        let latest = link.getAttribute("data-latest");
        load(link.getAttribute("data-url"), () => load(latest, () => reject(new Error(`Unable to load ${latest}`))));
    });
}

export function loadBundle(name) {
    if (!loading[name]) {
        let files = Array.from(document.querySelectorAll(`link[data-bundle="${name}"]`));

        loading[name] = Promise.all(files.map(link =>
            link.getAttribute("data-latest").endsWith(".css")
                ? loadFile("link", url => ({ rel: "stylesheet", href: url }), link)
                : loadFile("script", url => ({ src: url }), link)
        )).then(() => window.atlosBundles[name]);

        // Try again next time (e.g., if the user was offline)
        loading[name].catch(() => { delete loading[name]; });
    }

    return loading[name];
}

// Called by the bundles themselves
export function defineBundle(name, exports) {
    window.atlosBundles = Object.assign(window.atlosBundles || {}, { [name]: exports });
}
