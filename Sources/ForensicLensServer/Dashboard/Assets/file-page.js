// The page for one file.

import { api } from "./api.js";
import { detectorsCard, fileHeading, narrativeCard } from "./detail.js";
import { element } from "./dom.js";
import { readReport } from "./report.js";

export class FilePage {
  /// `actions` holds `back()` and `open(fileID)`.
  constructor(actions) {
    this.actions = actions;
    this.node = element("div", {});
    this.shown = null;
  }

  /// Shows `file`. `files` are all of the overview's, for the buttons to the
  /// previous and next one. Called again on every poll, it only rebuilds
  /// the page when the file's analysis has moved on, so a note being
  /// written is left alone.
  async show(batchID, file, files) {
    const key = `${file.id} ${file.status}`;
    if (key === this.shown) return;
    const isNewFile = this.shown?.split(" ")[0] !== file.id;
    this.shown = key;

    const raw = file.status === "complete" ? await api.report(batchID, file.id) : null;
    if (this.shown !== key) return;
    const parts = [this.navigation(file, files), fileHeading(file)];
    if (raw) parts.push(...this.results(file, readReport(raw, file.summary)));
    this.node.replaceChildren(...parts);
    if (isNewFile) document.getElementById("file-title")?.focus();
  }

  forget() {
    this.shown = null;
  }

  results(file, report) {
    return [narrativeCard(report), detectorsCard(report)];
  }

  navigation(file, files) {
    const index = files.findIndex(({ id }) => id === file.id);
    const neighbor = (offset, title) => {
      const other = index < 0 ? undefined : files[index + offset];
      return element("button", { type: "button", disabled: !other, onclick: () => this.actions.open(other.id) }, title);
    };
    return element("nav", { class: "row page-nav", "aria-label": "Files" },
      element("button", { type: "button", onclick: () => this.actions.back() }, "Back to the batch"),
      neighbor(-1, "Previous file"), neighbor(1, "Next file"));
  }
}
