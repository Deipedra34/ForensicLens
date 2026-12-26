// One file: the narrative, and what each detector found.

import { element } from "./dom.js";
import { detectorStatusBadge, detectorTitle, fileStatusBadge, formatNumber, formatSize, formatTime, kindNames } from "./format.js";
import { scoreCell } from "./table.js";

/// The top of the page: what the file is and how it scored.
export function fileHeading(file) {
  return element("section", { class: "card", "aria-label": "File" },
    element("h2", { tabindex: "-1", id: "file-title" }, file.name),
    element("p", { class: "muted" }, `${kindNames[file.kind] ?? "Unknown type"}, ${formatSize(file.size)}`),
    element("p", {}, fileStatusBadge(file.status)),
    file.error ? element("p", {}, element("strong", {}, "Why it failed: "), file.error.message) : null,
    file.summary ? element("p", {}, "Calibrated score: ", scoreCell(file)) : null);
}

export function narrativeCard(report) {
  const { explanation } = report;
  const card = element("section", { class: "card", "aria-label": "Narrative report" }, element("h2", {}, "What this means"));
  if (!explanation) {
    card.append(element("p", {}, `Assessment: ${report.verdict}. The plain-language report is turned off in this server's configuration.`));
    return card;
  }
  card.append(element("p", { class: "headline" }, explanation.headline), element("p", {}, explanation.summary));
  if (report.assessed !== undefined) {
    card.append(element("p", { class: "muted" }, `${report.assessed} of ${report.total} checks could assess this file.`));
  }
  if (report.audioSkipped) card.append(element("p", {}, `The audio track wasn't analyzed: ${report.audioSkipped}`));
  card.append(...list("Key findings", explanation.keyFindings.map((finding) => finding.text)), ...list("Keep in mind", explanation.caveats));
  if (explanation.walkthrough.length > 0) {
    card.append(element("details", {}, element("summary", {}, "Check by check"),
      element("ul", {}, explanation.walkthrough.map((entry) => element("li", {}, entry.text)))));
  }
  return card;
}

function list(title, texts) {
  return texts.length === 0 ? [] : [element("h3", {}, title), element("ul", {}, texts.map((text) => element("li", {}, text)))];
}

/// Every detector, those that fired first. One that didn't apply says so
/// instead of showing a score of 0, which would read as "clean".
export function detectorsCard(report) {
  const order = ["flagged", "failed", "clean", "notAssessed", "notApplicable"];
  const sorted = [...report.detectors].sort((a, b) => order.indexOf(a.status) - order.indexOf(b.status) || b.score - a.score);
  return element("section", { class: "card", "aria-label": "Detector results" },
    element("h2", {}, "Detector results"),
    sorted.map((detector) => element("details", { class: "detector", open: detector.status === "flagged" },
      element("summary", {},
        element("span", { class: "detector-name" }, detectorTitle(detector.name), " ", element("code", {}, detector.id)),
        detectorStatusBadge(detector.status),
        hasScore(detector) ? element("span", { class: "score" }, `${formatNumber(Math.round(detector.score * 10) / 10)}/100`) : null),
      element("p", {}, detector.text),
      detector.indicators.length === 0 ? null : element("ul", {}, detector.indicators.map((indicator) =>
        element("li", {}, indicator.message, places(indicator)))))));
}

export function hasScore(detector) {
  return detector.status === "flagged" || detector.status === "clean";
}

/// Where an indicator was seen, in words, for anyone who can't use the
/// overlay or the timeline.
function places({ regions = [], timeRanges = [] }) {
  const parts = [
    ...regions.map(({ x, y, width, height }) => `${width}×${height} at ${x}, ${y}`),
    ...timeRanges.map(({ start, end }) => (end > start ? `${formatTime(start)} to ${formatTime(end)}` : `at ${formatTime(start)}`)),
  ];
  if (parts.length === 0) return null;
  const shown = parts.slice(0, 12).join("; ");
  return element("div", { class: "muted" }, parts.length > 12 ? `${shown}; and ${parts.length - 12} more` : shown);
}
