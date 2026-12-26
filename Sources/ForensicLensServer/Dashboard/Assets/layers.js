// The overlay's layers: one for each detector that marked regions, with a
// checkbox to show or hide it.

import { element } from "./dom.js";
import { detectorTitle } from "./format.js";

// Every layer has a line pattern besides its color.
const colors = ["#e8590c", "#1c7ed6", "#c2255c", "#2f9e44", "#ae3ec9", "#0c8599", "#f08c00", "#5c7cfa"];
const dashes = ["none", "10 5", "3 4", "14 4 3 4", "6 3", "2 7"];

/// Which layers are shown, shared by every picture on the page.
export class Layers {
  constructor(reports) {
    this.hidden = new Set();
    this.listeners = [];
    this.entries = new Map();
    for (const report of reports) {
      for (const detector of report.detectors) {
        if (detector.regions.length === 0) continue;
        const count = (this.entries.get(detector.id)?.count ?? 0) + detector.regions.length;
        const index = this.entries.get(detector.id)?.index ?? this.entries.size;
        this.entries.set(detector.id, { name: detectorTitle(detector.name), count, index });
      }
    }
  }

  style(id) {
    const index = this.entries.get(id)?.index ?? 0;
    return { color: colors[index % colors.length], dash: dashes[index % dashes.length] };
  }

  onChange(listener) {
    this.listeners.push(listener);
    listener();
  }

  /// The checkboxes, or a sentence when nothing marked a region.
  toggles() {
    if (this.entries.size === 0) return element("p", { class: "muted" }, "No detector marked a region.");
    return element("fieldset", { class: "toggles" }, element("legend", {}, "Regions to show"),
      [...this.entries].map(([id, { name, count }]) => {
        const { color, dash } = this.style(id);
        const box = element("input", { type: "checkbox", onchange: () => this.set(id, box.checked) });
        box.checked = true;
        return element("label", {}, box,
          element("span", { class: "swatch", "aria-hidden": "true", style: { "border-color": color, "border-style": dash === "none" ? "solid" : "dashed" } }),
          `${name} (${count} region${count === 1 ? "" : "s"})`);
      }));
  }

  set(id, visible) {
    if (visible) this.hidden.delete(id);
    else this.hidden.add(id);
    for (const listener of this.listeners) listener();
  }
}
