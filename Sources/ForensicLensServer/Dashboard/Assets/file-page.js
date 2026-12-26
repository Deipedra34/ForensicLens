// The page for one file.

import { api } from "./api.js";
import { detectorsCard, fileHeading, narrativeCard } from "./detail.js";
import { element } from "./dom.js";
import { Layers } from "./layers.js";
import { createPicture } from "./picture.js";
import { readReport } from "./report.js";
import { reviewCard } from "./review.js";
import { Viewport } from "./stage.js";
import { timelineCard } from "./timeline.js";

export class FilePage {
  /// `actions` holds `back()`, `open(fileID)` and `changed()`, called after
  /// a review was saved.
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
    parts.push(reviewCard(file, async (status, note) => {
      const review = await api.review(batchID, file.id, status, note);
      this.actions.changed();
      return review;
    }));
    if (raw) parts.push(...this.results(file, readReport(raw, file.summary)));
    this.node.replaceChildren(...parts);
    if (isNewFile) document.getElementById("file-title")?.focus();
  }

  forget() {
    this.shown = null;
  }

  results(file, report) {
    const parts = [narrativeCard(report), detectorsCard(report)];
    if (file.kind === "image") parts.splice(1, 0, this.pictureCard(file, report));
    if (report.timeline) parts.splice(1, 0, timelineCard(report));
    return parts;
  }

  pictureCard(file, report) {
    const layers = new Layers([report]);
    const viewport = new Viewport();
    return element("section", { class: "card", "aria-label": "Regions" }, element("h2", {}, "Where it was found"),
      layers.toggles(), viewport.controls(), createPicture({ file, report, layers, viewport }));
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
