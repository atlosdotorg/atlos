// Loaded only by sites that don't use a map provider.
import { feature, mesh } from "topojson-client";
import world from "world-atlas/countries-50m.json";

window.OUTLINE = {
    land: feature(world, world.objects.land),
    borders: mesh(world, world.objects.countries, (a, b) => a !== b),
};
