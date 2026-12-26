// The batch: adding files to it and what's happening to them.

import { api } from "./api.js";
import { element } from "./dom.js";

/// The top of the batch page: which batch it is, when it expires, and
/// where to drop files.
export class BatchHeader {
  /// `actions` holds `addFiles(files)`, `openBatch(id)`, `newBatch()`,
  /// `exportBatch(format)` and `dismissRefused()`.
  constructor(actions) {
    this.actions = actions;
    this.picker = element("select", { id: "batch-picker", onchange: () => actions.openBatch(this.picker.value) });
    this.expiry = element("p", { class: "muted" });
    this.progress = element("p", { role: "status" });
    this.refused = element("div", { hidden: true });
    this.limits = element("p", { class: "muted" });
    this.input = element("input", {
      type: "file", multiple: true, id: "file-input", class: "visually-hidden", tabindex: "-1", "aria-label": "Files to analyze",
      onchange: () => {
        actions.addFiles([...this.input.files]);
        this.input.value = "";
      },
    });
    this.exports = element("div", { class: "row" },
      element("button", { type: "button", onclick: () => actions.exportBatch("json") }, "Export JSON"),
      element("button", { type: "button", onclick: () => actions.exportBatch("csv") }, "Export CSV"));
    this.node = element("div", {},
      element("section", { class: "card", "aria-label": "Batch" },
        element("div", { class: "row spread" },
          element("div", { class: "row" },
            element("label", { for: "batch-picker" }, "Batch"), this.picker,
            element("button", { type: "button", onclick: () => actions.newBatch() }, "New batch")),
          this.exports),
        this.expiry,
        this.dropZone(),
        this.progress, this.refused));
  }

  dropZone() {
    const zone = element("div", { class: "drop-zone" },
      element("p", {}, element("strong", {}, "Drop images, videos and audio files here"), " or"),
      element("button", { type: "button", class: "primary", id: "choose-files", onclick: () => this.input.click() }, "Choose files"),
      this.input, this.limits);
    for (const name of ["dragenter", "dragover"]) {
      zone.addEventListener(name, (event) => {
        event.preventDefault();
        zone.classList.add("dragging");
      });
    }
    zone.addEventListener("dragleave", () => zone.classList.remove("dragging"));
    zone.addEventListener("drop", (event) => {
      event.preventDefault();
      zone.classList.remove("dragging");
      this.actions.addFiles([...event.dataTransfer.files]);
    });
    return zone;
  }

  showBatches(batches, current) {
    // Replacing the options closes the list if it's open.
    const next = JSON.stringify([batches, current]);
    if (next === this.shownBatches) return;
    this.shownBatches = next;
    this.picker.replaceChildren(...batches.map((batch) => {
      const started = new Date(batch.createdAt).toLocaleString();
      const files = `${batch.fileCount} file${batch.fileCount === 1 ? "" : "s"}`;
      return element("option", { value: batch.id, selected: batch.id === current }, `${started}, ${files}, ${batch.reviewedCount} reviewed`);
    }));
    this.picker.value = current;
  }

  showBatch({ batch, limits }) {
    if (batch.expiresAt) {
      this.expiry.textContent = `This batch, with its reviews and notes, is deleted at ${new Date(batch.expiresAt).toLocaleTimeString()}. Export it before then to keep it.`;
    } else if (batch.finishedCount < batch.fileCount) {
      this.expiry.textContent = `${batch.finishedCount} of ${batch.fileCount} files analyzed.`;
    } else {
      this.expiry.textContent = "This server keeps batches, so this one doesn't expire.";
    }
    const megabytes = Math.floor(limits.maxUploadBytes / 1024 / 1024);
    this.limits.textContent = `Up to ${limits.maxFiles} files in a batch, ${megabytes} MB each. ${batch.fileCount} so far.`;
  }

  showUploads(uploader) {
    this.progress.textContent = uploader.progress ?? "";
    this.refused.hidden = uploader.refused.length === 0;
    this.refused.replaceChildren(
      element("h3", {}, `${uploader.refused.length} file${uploader.refused.length === 1 ? " wasn't" : "s weren't"} added`),
      element("ul", {}, uploader.refused.map(({ name, reason }) => element("li", {}, element("strong", {}, name), `: ${reason}`))),
      element("button", { type: "button", onclick: () => this.actions.dismissRefused() }, "Dismiss"));
  }
}

/// The batch to show first: the one asked for, else the newest, else a new one.
export async function chooseBatch(wanted) {
  const batches = await api.batches();
  if (wanted && batches.some((batch) => batch.id === wanted)) return wanted;
  if (batches.length > 0) return batches[0].id;
  return (await api.createBatch()).batch.id;
}
