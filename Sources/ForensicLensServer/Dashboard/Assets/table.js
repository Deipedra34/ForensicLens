// The overview: one row per file.

import { announce, element } from "./dom.js";
import { detectorTitle, fileStatusBadge, kindNames, reviewStatusBadge, scoreText } from "./format.js";

export class OverviewTable {
  /// `actions` holds `open(fileID)`, `sort(key)` and `compare(fileIDs)`.
  constructor(actions) {
    this.actions = actions;
    this.shown = "";
    /// Picked for comparison, in the order they were picked. It outlives
    /// sorting and filtering.
    this.selected = new Set();
    this.compare = element("button", { type: "button", onclick: () => actions.compare([...this.selected]) });
    this.clear = element("button", { type: "button", onclick: () => this.clearSelection() }, "Clear selection");
    this.caption = element("caption", {});
    this.head = element("thead", {});
    this.body = element("tbody", {});
    this.node = element("section", { "aria-label": "Files" },
      element("div", { class: "row" }, this.compare, this.clear),
      element("div", { class: "table-scroll" }, element("table", { class: "overview" }, this.caption, this.head, this.body)));
    this.showSelection();
  }

  show(response, query) {
    // Rebuilding the rows on every poll would lose the focus and any
    // selected text, so it only happens when something changed.
    const next = JSON.stringify([response.files, response.batch.fileCount, query]);
    if (next === this.shown) return;
    this.shown = next;

    const focused = document.activeElement?.dataset?.focusKey;
    const { files } = response;
    const total = response.batch.fileCount;
    this.caption.textContent = total === 0 ? "No files yet." : `${files.length} of ${total} file${total === 1 ? "" : "s"} shown`;
    this.head.replaceChildren(this.header(query));
    this.body.replaceChildren(...files.map((file) => this.row(file)));
    if (focused) this.node.querySelector(`[data-focus-key="${CSS.escape(focused)}"]`)?.focus();
  }

  clearSelection() {
    this.selected.clear();
    for (const box of this.body.querySelectorAll("input")) box.checked = false;
    this.showSelection();
  }

  showSelection() {
    const count = this.selected.size;
    this.compare.disabled = count < 2;
    this.compare.textContent = count < 2 ? "Select two or more files to compare" : `Compare ${count} files`;
    this.clear.hidden = count === 0;
  }

  /// The box that picks `file` for comparison; only analyzed files have
  /// anything to compare.
  selectionBox(file) {
    if (file.status !== "complete") return null;
    const box = element("input", { type: "checkbox", "aria-label": `Compare ${file.name}`, "data-focus-key": `select-${file.id}`,
      onchange: () => {
        if (box.checked) this.selected.add(file.id);
        else this.selected.delete(file.id);
        this.showSelection();
      } });
    box.checked = this.selected.has(file.id);
    return box;
  }

  focus(fileID) {
    this.node.querySelector(`[data-focus-key="open-${CSS.escape(fileID)}"]`)?.focus();
  }

  header(query) {
    const sortable = (key, title) => {
      const active = query.sort === key;
      const arrow = active ? (query.order === "asc" ? "▲" : "▼") : "";
      return element("th", { scope: "col", "aria-sort": active ? (query.order === "asc" ? "ascending" : "descending") : "none" },
        element("button", { type: "button", class: "sort", "data-focus-key": `sort-${key}`, onclick: () => this.actions.sort(key) },
          title, element("span", { "aria-hidden": "true" }, ` ${arrow}`)));
    };
    const plain = (title) => element("th", { scope: "col" }, title);
    return element("tr", {}, plain("Compare"), sortable("name", "File"), plain("Type"), sortable("status", "Status"),
      sortable("score", "Calibrated score"), plain("Detectors that fired"), plain("Review"));
  }

  row(file) {
    return element("tr", {},
      element("td", {}, this.selectionBox(file)),
      element("th", { scope: "row" },
        element("button", { type: "button", class: "link", "data-focus-key": `open-${file.id}`, onclick: () => this.actions.open(file.id) }, file.name)),
      element("td", {}, kindNames[file.kind] ?? "Unknown"),
      element("td", {}, fileStatusBadge(file.status), file.error ? element("div", { class: "reason" }, file.error.message) : null),
      element("td", {}, scoreCell(file)),
      element("td", {}, firedDetectors(file)),
      element("td", {}, reviewStatusBadge(file.review.status)));
  }
}

/// The score with a bar as long as it is, and the verdict in words.
export function scoreCell(file) {
  const score = file.summary?.score;
  return [
    element("span", { class: "score" }, scoreText(file)),
    score === undefined ? null : element("span", { class: "bar", "aria-hidden": "true" }, element("span", { class: "fill", style: { width: `${score}%` } })),
    file.summary && score !== undefined ? element("div", { class: "muted" }, file.summary.verdict) : null,
  ];
}

function firedDetectors(file) {
  if (!file.summary) return "–";
  const fired = file.summary.detectors.filter((detector) => detector.status === "flagged");
  if (fired.length === 0) return element("span", { class: "muted" }, "None");
  return element("ul", { class: "chips" }, fired.map((detector) => element("li", { title: detectorTitle(detector.name) }, detector.id)));
}

/// The next sort after clicking on column `key`: a new column starts in the
/// order that's most useful for it, the same one turns around.
export function nextSort(query, key) {
  let order = key === "name" ? "asc" : "desc";
  if (query.sort === key) order = query.order === "asc" ? "desc" : "asc";
  announce(`Sorted by ${key}, ${order === "asc" ? "ascending" : "descending"}`);
  return { ...query, sort: key, order };
}
