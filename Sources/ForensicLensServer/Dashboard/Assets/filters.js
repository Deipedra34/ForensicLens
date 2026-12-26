// The overview's filters. The server does the filtering; this only collects
// what to ask it for.

import { element } from "./dom.js";
import { detectorTitle, kindNames } from "./format.js";

export class Filters {
  /// `onChange` gets the filter as query parameters.
  constructor(onChange) {
    this.onChange = onChange;
    this.shownDetectors = "";
    const changed = () => this.changed();
    this.kind = element("select", { id: "filter-kind", onchange: changed },
      element("option", { value: "" }, "All types"),
      Object.entries(kindNames).map(([value, name]) => element("option", { value }, name)));
    this.detector = element("select", { id: "filter-detector", onchange: changed }, element("option", { value: "" }, "Any detector"));
    const score = (id, placeholder) => element("input", { id, type: "number", min: 0, max: 100, step: "any", placeholder, onchange: changed });
    this.minScore = score("filter-min", "0");
    this.maxScore = score("filter-max", "100");
    this.problem = element("p", { role: "alert", class: "problem", hidden: true });
    this.node = element("section", { class: "filters", "aria-label": "Filters" },
      element("div", { class: "row" },
        element("label", { for: "filter-kind" }, "Type"), this.kind,
        element("label", { for: "filter-detector" }, "Fired"), this.detector,
        element("label", { for: "filter-min" }, "Score from"), this.minScore,
        element("label", { for: "filter-max" }, "to"), this.maxScore,
        element("button", { type: "button", onclick: () => this.clear() }, "Clear filters")),
      this.problem);
  }

  changed() {
    const minimum = this.minScore.value;
    const maximum = this.maxScore.value;
    let problem = "";
    if (!this.minScore.checkValidity() || !this.maxScore.checkValidity()) problem = "Scores go from 0 to 100.";
    else if (minimum !== "" && maximum !== "" && Number(minimum) > Number(maximum)) problem = "The lowest score is above the highest one.";
    this.problem.textContent = problem;
    this.problem.hidden = problem === "";
    if (problem !== "") return;
    this.onChange({ kind: this.kind.value, detector: this.detector.value, minScore: minimum, maxScore: maximum });
  }

  clear() {
    for (const control of [this.kind, this.detector, this.minScore, this.maxScore]) control.value = "";
    this.changed();
  }

  /// Offers the detectors that ran on this batch, plugins' included.
  showDetectors(detectors) {
    const next = JSON.stringify(detectors);
    if (next === this.shownDetectors) return;
    this.shownDetectors = next;
    const selected = this.detector.value;
    this.detector.replaceChildren(element("option", { value: "" }, "Any detector"),
      ...detectors.map(({ id, name }) => element("option", { value: id }, `${detectorTitle(name)} – ${id}`)));
    this.detector.value = detectors.some(({ id }) => id === selected) ? selected : "";
  }
}
