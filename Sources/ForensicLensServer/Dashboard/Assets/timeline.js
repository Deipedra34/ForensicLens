// When in a video or a recording each detector found something.

import { element } from "./dom.js";
import { detectorTitle, formatNumber, formatTime } from "./format.js";

export function timelineCard(report) {
  return element("section", { class: "card", "aria-label": "Timeline" }, element("h2", {}, "When it was found"), createTimeline(report));
}

/// A lane for each detector with findings at a time, and the same in words.
export function createTimeline(report) {
  const { timeline } = report;
  const lanes = report.detectors.filter((detector) => detector.status === "flagged" && detector.timeRanges.length > 0);
  if (lanes.length === 0) {
    return element("p", { class: "muted" }, `No detector pointed at a particular time in these ${formatTime(timeline.duration)}.`);
  }
  // A file can turn out slightly longer than its duration says.
  const duration = Math.max(timeline.duration, ...lanes.flatMap((lane) => lane.timeRanges.map((range) => range.end)), 0.001);
  const percent = (seconds) => `${Math.min(100, (Math.max(0, seconds) / duration) * 100)}%`;

  const chart = element("div", { class: "timeline", "aria-hidden": "true" },
    lanes.map((lane) => element("div", { class: "lane" },
      element("div", { class: "lane-name" }, detectorTitle(lane.name)),
      element("div", { class: "track" }, lane.timeRanges.map((range) => element("span", {
        class: "stretch", title: rangeText(range), style: { left: percent(range.start), width: percent(range.end - range.start) },
      }))))),
    samplesLane(timeline.samples ?? [], percent),
    element("div", { class: "lane" }, element("div", { class: "lane-name" }),
      element("div", { class: "axis" }, [0, 0.25, 0.5, 0.75, 1].map((part) =>
        element("span", { style: { left: `${part * 100}%` } }, formatTime(duration * part))))));
  const words = element("table", { class: "ranges" }, element("caption", {}, "The same as a list"),
    element("thead", {}, element("tr", {}, ["Detector", "When", "Score"].map((title) => element("th", { scope: "col" }, title)))),
    element("tbody", {}, lanes.map((lane) => element("tr", {},
      element("th", { scope: "row" }, detectorTitle(lane.name)),
      element("td", {}, lane.timeRanges.map(rangeText).join("; ")),
      element("td", {}, formatNumber(Math.round(lane.score * 10) / 10))))));
  return element("div", {}, chart, element("div", { class: "table-scroll" }, words));
}

/// The frames of a video that were looked at; nothing in between was.
function samplesLane(samples, percent) {
  if (samples.length === 0) return null;
  return element("div", { class: "lane" }, element("div", { class: "lane-name" }, "Frames analyzed"),
    element("div", { class: "track" }, samples.map((sample) => element("span", {
      class: "sample", title: `Frame ${sample.frameNumber} at ${formatTime(sample.time)}`, style: { left: percent(sample.time) },
    }))));
}

const rangeText = ({ start, end }) => (end > start ? `${formatTime(start)} to ${formatTime(end)}` : formatTime(start));
