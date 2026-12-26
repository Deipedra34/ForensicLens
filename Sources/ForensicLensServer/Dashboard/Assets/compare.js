// Two or more files next to each other: a column each, a row for each
// thing to compare, so scores and detector results line up.

import { api } from "./api.js";
import { hasScore } from "./detail.js";
import { element } from "./dom.js";
import { detectorStatusBadge, detectorTitle, formatNumber, kindNames, reviewStatusBadge } from "./format.js";
import { Layers } from "./layers.js";
import { createPicture } from "./picture.js";
import { readReport } from "./report.js";
import { Viewport } from "./stage.js";
import { scoreCell } from "./table.js";
import { createTimeline } from "./timeline.js";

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
      ...this.parts(columns).filter((part) => part !== null));
    if (isNew) document.getElementById("compare-title")?.focus();
  }

  forget() {
    this.shown = null;
  }

  parts(columns) {
    const pictures = this.pictures(columns);
    return [pictures.controls, element("div", { class: "table-scroll" }, element("table", { class: "comparison" },
      element("thead", {}, element("tr", {}, element("td", {}),
        columns.map(({ file }) => element("th", { scope: "col" },
          element("button", { type: "button", class: "link", onclick: () => this.actions.open(file.id) }, file.name))))),
      element("tbody", {}, pictures.row, this.rows(columns))))];
  }

  /// The images' row. They share a viewport and layers, so zooming, moving
  /// or hiding a detector in one does the same in all of them.
  pictures(columns) {
    const images = columns.filter(({ file }) => file.kind === "image");
    if (images.length === 0) return { controls: null, row: null };
    const layers = new Layers(images.map(({ report }) => report));
    const viewport = new Viewport();
    return {
      controls: element("div", {}, layers.toggles(), viewport.controls()),
      row: element("tr", {}, element("th", { scope: "row" }, "Picture"), columns.map(({ file, report }) =>
        element("td", {}, file.kind === "image" ? createPicture({ file, report, layers, viewport }) : element("span", { class: "muted" }, "Not an image")))),
    };
  }

  rows(columns) {
    const row = (title, cell) => element("tr", {}, element("th", { scope: "row" }, title), columns.map((column) => element("td", {}, cell(column))));
    const hasTimelines = columns.some(({ report }) => report.timeline);
    return [
      hasTimelines ? row("Timeline", ({ report }) => (report.timeline ? createTimeline(report) : element("span", { class: "muted" }, "Not a video or a recording"))) : null,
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
