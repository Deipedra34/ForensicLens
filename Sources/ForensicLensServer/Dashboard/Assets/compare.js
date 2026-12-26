// Two or more files next to each other: a column each, a row for each
// thing to compare, so scores and detector results line up.

import { api } from "./api.js";
import { hasScore } from "./detail.js";
import { element } from "./dom.js";
import { detectorStatusBadge, detectorTitle, formatNumber, kindNames, reviewStatusBadge } from "./format.js";
import { readReport } from "./report.js";
import { scoreCell } from "./table.js";

export class ComparePage {
  /// `actions` holds `back()` and `open(fileID)`.
  constructor(actions) {
    this.actions = actions;
    this.node = element("div", {});
    this.shown = null;
  }

  /// Compares `files`, all of them analyzed. Finished results don't change,
  /// so being called again for the same files only matters for reviews.
  async show(batchID, files) {
    const key = JSON.stringify(files.map((file) => [file.id, file.review]));
    if (key === this.shown) return;
    const isNew = this.shown === null;
    this.shown = key;
    const columns = await Promise.all(files.map(async (file) => ({ file, report: readReport(await api.report(batchID, file.id), file.summary) })));
    if (this.shown !== key) return;
    this.node.replaceChildren(
      element("nav", { class: "row page-nav", "aria-label": "Files" },
        element("button", { type: "button", onclick: () => this.actions.back() }, "Back to the batch")),
      element("h2", { tabindex: "-1", id: "compare-title" }, `Comparing ${files.length} files`),
      ...this.parts(columns));
    if (isNew) document.getElementById("compare-title")?.focus();
  }

  forget() {
    this.shown = null;
  }

  parts(columns) {
    return [element("div", { class: "table-scroll" }, element("table", { class: "comparison" },
      element("thead", {}, element("tr", {}, element("td", {}),
        columns.map(({ file }) => element("th", { scope: "col" },
          element("button", { type: "button", class: "link", onclick: () => this.actions.open(file.id) }, file.name))))),
      element("tbody", {}, this.rows(columns))))];
  }

  rows(columns) {
    const row = (title, cell) => element("tr", {}, element("th", { scope: "row" }, title), columns.map((column) => element("td", {}, cell(column))));
    return [
      row("Type", ({ file }) => kindNames[file.kind] ?? "Unknown"),
      row("Calibrated score", ({ file }) => scoreCell(file)),
      row("Review", ({ file }) => [reviewStatusBadge(file.review.status), file.review.note ? element("div", { class: "reason" }, file.review.note) : null]),
      ...detectorRows(columns).map(({ id, name }) => row(detectorTitle(name), ({ report }) => detectorCell(report, id))),
    ];
  }
}

/// Every detector that ran on any of the files, once, so files of different
/// types still line up.
function detectorRows(columns) {
  const detectors = columns.flatMap(({ report }) => report.detectors);
  return [...new Map(detectors.map((detector) => [detector.id, detector])).values()];
}

function detectorCell(report, id) {
  const detector = report.detectors.find((candidate) => candidate.id === id);
  if (!detector) return element("span", { class: "muted" }, "Not run on this type");
  return [detectorStatusBadge(detector.status),
    hasScore(detector) ? element("span", { class: "score" }, ` ${formatNumber(Math.round(detector.score * 10) / 10)}`) : null,
    detector.status === "flagged" ? element("div", { class: "reason" }, detector.text) : null];
}
