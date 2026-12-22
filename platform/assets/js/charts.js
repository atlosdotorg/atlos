// Loaded on pages with charts; see `load_bundle.js`.
import "vega"
import "vega-lite"
import vegaEmbed from "vega-embed"
import { defineBundle } from "./load_bundle"

defineBundle("charts", { vegaEmbed });
