// A picture with the flagged regions on it, to zoom into and move around.

import { element, svgElement } from "./dom.js";

const maximumZoom = 32;
const height = 440;

/// What part of a picture is in view. Pictures that share one stay in step:
/// the center is a fraction of the picture's size and the zoom is relative
/// to the whole picture fitting, so it works across different sizes.
export class Viewport {
  constructor() {
    this.zoom = 1;
    this.x = 0.5;
    this.y = 0.5;
    this.listeners = [];
  }

  onChange(listener) {
    this.listeners.push(listener);
  }

  set(zoom, x, y) {
    this.zoom = clamp(zoom, 1, maximumZoom);
    // At zoom 1 the whole picture is in view and there's nowhere to go.
    const margin = 0.5 / this.zoom;
    this.x = clamp(x, margin, 1 - margin);
    this.y = clamp(y, margin, 1 - margin);
    for (const listener of this.listeners) listener();
  }

  controls() {
    const level = element("output", { "aria-label": "Zoom" });
    this.onChange(() => { level.textContent = `${Math.round(this.zoom * 100)}%`; });
    this.set(this.zoom, this.x, this.y);
    const button = (label, text, action) => element("button", { type: "button", "aria-label": label, onclick: action }, text);
    return element("div", { class: "row zoom", role: "group", "aria-label": "Zoom" },
      button("Zoom out", "−", () => this.set(this.zoom / 1.5, this.x, this.y)), level,
      button("Zoom in", "+", () => this.set(this.zoom * 1.5, this.x, this.y)),
      element("button", { type: "button", onclick: () => this.set(1, 0.5, 0.5) }, "Fit"),
      element("span", { class: "muted" }, "Drag or use the arrow keys to move, + and − to zoom, 0 to fit. Ctrl or ⌘ with the wheel also zooms."));
  }
}

/// - `canvas`: the picture, or `null` to show the regions on an empty frame.
/// - `report`: whose detectors' regions to draw.
/// - `layers`, `viewport`: shared by every picture on the page.
export function createStage({ name, canvas, report, layers, viewport }) {
  const marked = report.detectors.filter((detector) => detector.regions.length > 0);
  const size = canvas ? { width: canvas.width, height: canvas.height } : extent(marked);
  const drawings = marked.map((detector) => {
    const { color, dash } = layers.style(detector.id);
    return [detector.id, svgElement("g", {}, detector.regions.map((region) =>
      svgElement("rect", { x: region.x, y: region.y, width: region.width, height: region.height,
        class: "region", stroke: color, "stroke-dasharray": dash }, svgElement("title", {}, detector.name))))];
  });
  const overlay = svgElement("svg", { viewBox: `0 0 ${size.width} ${size.height}`, "aria-hidden": "true" }, drawings.map(([, group]) => group));
  const content = element("div", { class: canvas ? "stage-content" : "stage-content empty" }, canvas, overlay);
  const stage = element("div", { class: "stage", tabindex: "0", role: "group", "aria-label": `Picture: ${name}`, style: { height: `${height}px` } }, content);

  layers.onChange(() => {
    for (const [id, group] of drawings) group.style.setProperty("display", layers.hidden.has(id) ? "none" : "");
  });

  const place = () => {
    if (stage.clientWidth === 0) return;
    const fit = Math.min(stage.clientWidth / size.width, stage.clientHeight / size.height);
    const width = size.width * fit * viewport.zoom;
    const tall = size.height * fit * viewport.zoom;
    content.style.setProperty("width", `${width}px`);
    content.style.setProperty("height", `${tall}px`);
    content.style.setProperty("transform", `translate(${stage.clientWidth / 2 - viewport.x * width}px, ${stage.clientHeight / 2 - viewport.y * tall}px)`);
  };
  viewport.onChange(place);
  new ResizeObserver(place).observe(stage);

  /// Moves the view by that many pixels of this picture on screen.
  const move = (dx, dy) => viewport.set(viewport.zoom, viewport.x + dx / content.clientWidth, viewport.y + dy / content.clientHeight);

  stage.addEventListener("keydown", (event) => {
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    const actions = {
      "+": () => viewport.set(viewport.zoom * 1.5, viewport.x, viewport.y),
      "=": () => viewport.set(viewport.zoom * 1.5, viewport.x, viewport.y),
      "-": () => viewport.set(viewport.zoom / 1.5, viewport.x, viewport.y),
      "0": () => viewport.set(1, 0.5, 0.5),
      ArrowLeft: () => move(-60, 0),
      ArrowRight: () => move(60, 0),
      ArrowUp: () => move(0, -60),
      ArrowDown: () => move(0, 60),
    };
    if (!Object.hasOwn(actions, event.key)) return;
    event.preventDefault();
    actions[event.key]();
  });
  stage.addEventListener("pointerdown", (event) => {
    if (event.button !== 0) return;
    stage.setPointerCapture(event.pointerId);
    stage.classList.add("moving");
  });
  stage.addEventListener("pointermove", (event) => {
    if (stage.hasPointerCapture(event.pointerId)) move(-event.movementX, -event.movementY);
  });
  stage.addEventListener("lostpointercapture", () => stage.classList.remove("moving"));
  stage.addEventListener("wheel", (event) => {
    // The plain wheel still scrolls the page.
    if (!event.ctrlKey && !event.metaKey) return;
    event.preventDefault();
    const box = content.getBoundingClientRect();
    const x = (event.clientX - box.left) / box.width;
    const y = (event.clientY - box.top) / box.height;
    const before = viewport.zoom;
    const after = clamp(before * Math.exp(-event.deltaY / 200), 1, maximumZoom);
    // Keeps what's under the pointer there.
    viewport.set(after, x + (viewport.x - x) * before / after, y + (viewport.y - y) * before / after);
  }, { passive: false });
  return stage;
}

/// Room for every region, when the picture's own size isn't known.
function extent(detectors) {
  const regions = detectors.flatMap((detector) => detector.regions);
  return {
    width: Math.max(1, ...regions.map((region) => region.x + region.width)),
    height: Math.max(1, ...regions.map((region) => region.y + region.height)),
  };
}

const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
