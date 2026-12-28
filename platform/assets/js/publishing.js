// The Publish page; see PublishComponent

const SIZES = { phone: 390, desktop: 1280 };

// Shows the public site beside the choices, and loads it again when they change.
// The server says that something changed with `data-version`, and with `data-show` where
// in the site to see it: "intro", "map", or the slug of an incident. `data-field` is the label
// of the detail that was ticked.
export const SitePreview = {
    mounted() {
        this.box = this.el.querySelector("[data-frame]");
        this.version = this.el.dataset.version;
        this.size = this.el.dataset.size;
        this.resizer = new ResizeObserver(() => this.fit());
        this.resizer.observe(this.box);
        // Sending the download's form makes the browser drop a site that was still loading
        this.resume = () => this.next && this.load();
        window.addEventListener("publish:downloading", this.resume);
        this.load();
    },
    updated() {
        this.fit();
        if (this.el.dataset.size != this.size) {
            // The map fits itself to the screen only when it loads
            this.size = this.el.dataset.size;
            this.load();
        }
        if (this.el.dataset.version == this.version) return;
        this.version = this.el.dataset.version;
        clearTimeout(this.timer);
        this.timer = setTimeout(() => this.load(), 500);
    },
    destroyed() {
        clearTimeout(this.timer);
        this.resizer.disconnect();
        window.removeEventListener("publish:downloading", this.resume);
    },
    // The new one loads behind the old one, so that nothing flashes
    load() {
        const next = document.createElement("iframe");
        next.title = "Preview of your site";
        next.className = "absolute top-0 left-0 border-0 bg-white";
        next.style.opacity = "0";
        next.src = this.el.dataset.src + this.address();
        this.next?.remove();
        this.next = next;
        next.addEventListener("load", () => setTimeout(() => {
            if (this.next != next) return;
            this.scroll(next);
            this.frame?.remove();
            this.frame = next;
            this.next = null;
            next.style.opacity = "1";
        }, 350));
        this.box.append(next);
        this.fit();
    },
    // Keeps an open incident where it was, and brings the detail that changed into view.
    // Not with scrollIntoView, which would scroll this page too.
    scroll(next) {
        const panel = frame => frame?.contentDocument?.querySelector(".open .panel .body");
        const [body, before] = [panel(next), panel(this.frame)];
        const details = body?.querySelector("dl");
        if (!details) return;
        const top = elem => elem.getBoundingClientRect().top - body.getBoundingClientRect().top;
        if (before) body.scrollTop = before.scrollTop;
        else if (this.el.dataset.show) body.scrollTop += top(details) - 90;
        const row = Array.from(details.children).find(row => row.querySelector("dt")?.textContent == this.el.dataset.field);
        if (row && (top(row) < 0 || top(row) + row.offsetHeight > body.clientHeight))
            body.scrollTop += top(row) - (body.clientHeight - row.offsetHeight) / 2;
    },
    address() {
        const show = this.el.dataset.show;
        const now = this.frame?.contentWindow?.location.hash || "";
        if (show == "intro") return "";
        if (show == "map") return "#/map";
        // Stays with an incident that is open already
        if (show && !/^#\/\w+\/[^?]/.test(now)) return "#/cards/" + encodeURIComponent(show);
        return now;
    },
    fit() {
        // A phone is shown at its real size, a computer is made to fit
        const phone = this.el.dataset.size == "phone";
        const width = phone ? Math.min(SIZES.phone, this.box.clientWidth) : SIZES.desktop;
        const scale = phone ? 1 : this.box.clientWidth / width;
        for (const frame of this.box.querySelectorAll("iframe")) {
            frame.style.width = width + "px";
            frame.style.left = phone ? (this.box.clientWidth - width) / 2 + "px" : "0";
            frame.style.height = (phone ? Math.min(844, this.box.clientHeight) : this.box.clientHeight / scale) + "px";
            frame.style.transform = `scale(${scale})`;
            frame.style.transformOrigin = "0 0";
        }
    }
};

// Browsers don't tell a page when a download starts, so the server sends back a cookie
// with the token that was asked with
export const SiteDownload = {
    mounted() {
        const button = this.el.querySelector("button");
        const label = button.querySelector("[data-label]");
        const status = document.getElementById("publish-download-status");
        const ready = label.textContent;

        const finish = message => {
            clearInterval(this.timer);
            button.disabled = false;
            label.textContent = ready;
            status.textContent = message;
            window.dispatchEvent(new Event("publish:downloading"));
        };

        this.el.addEventListener("submit", event => {
            // LiveView stops the whole page when a form is submitted, expecting to leave
            // it. A download doesn't leave, so the form is sent without it noticing.
            event.preventDefault();
            const token = Array.from(crypto.getRandomValues(new Uint8Array(12)), b => b.toString(16).padStart(2, "0")).join("");
            const started = Date.now();
            this.el.elements.token.value = token;
            status.textContent = "";
            label.textContent = "Preparing…";
            button.disabled = true;
            this.el.submit();
            this.timer = setInterval(() => {
                if (document.cookie.split("; ").includes("publish_download=" + token)) {
                    finish("Download started.");
                    const steps = document.getElementById("publish-online");
                    steps.open = true;
                    steps.scrollIntoView({ block: "nearest", behavior: "smooth" });
                } else if (Date.now() - started > 10 * 60 * 1000) {
                    finish("This is taking a long time. Check your downloads, or try again.");
                }
            }, 300);
        });
    },
    destroyed() {
        clearInterval(this.timer);
    }
};
