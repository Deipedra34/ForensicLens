// How results read. Every status has a word and a symbol, so none of them
// depends on color.

import { element } from "./dom.js";

export const kindNames = { image: "Image", video: "Video", audio: "Audio" };

const fileStatuses = {
  queued: ["◌", "Queued"],
  running: ["◐", "Analyzing"],
  complete: ["✓", "Done"],
  failed: ["✕", "Failed"],
};

const detectorStatuses = {
  flagged: ["▲", "Fired"],
  clean: ["✓", "Nothing found"],
  notApplicable: ["–", "Not applicable"],
  notAssessed: ["?", "Not assessed"],
  failed: ["✕", "Check failed"],
};

export const reviewStatuses = {
  unreviewed: ["○", "Unreviewed"],
  cleared: ["✓", "Cleared"],
  needsAttention: ["!", "Needs attention"],
};

function badge(kind, status, table) {
  const [symbol, text] = table[status] ?? ["?", String(status)];
  return element("span", { class: `badge ${kind}-${table[status] ? status : "unknown"}` },
    element("span", { class: "symbol", "aria-hidden": "true" }, symbol), text);
}

export const fileStatusBadge = (status) => badge("file", status, fileStatuses);
export const detectorStatusBadge = (status) => badge("detector", status, detectorStatuses);
export const reviewStatusBadge = (status) => badge("review", status, reviewStatuses);

/// "the re-save check (ELA)" -> "Re-save check (ELA)", for headings.
export function detectorTitle(name) {
  const short = name.replace(/^the /, "");
  return short.charAt(0).toUpperCase() + short.slice(1);
}

export function formatNumber(value) {
  return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

/// "72.5", or why there's no score.
export function scoreText(file) {
  if (file.summary === undefined) return "–";
  return file.summary.score === undefined ? "Inconclusive" : formatNumber(Math.round(file.summary.score * 10) / 10);
}

export function formatSize(bytes) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

/// Seconds as "1:05.3".
export function formatTime(seconds) {
  const tenths = Math.round(seconds * 10);
  const minutes = Math.floor(tenths / 600);
  return `${minutes}:${((tenths % 600) / 10).toFixed(1).padStart(4, "0")}`;
}
