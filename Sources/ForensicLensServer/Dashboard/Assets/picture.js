// A file's picture with its overlay, or what to do about there being none.

import { element } from "./dom.js";
import { drawPreview } from "./preview.js";
import { createStage } from "./stage.js";
import { localFiles } from "./uploads.js";

/// The picture for `file`. If this page doesn't have the file any more (it
/// was reloaded), it offers to pick it again, which only opens it here.
export function createPicture({ file, report, layers, viewport }) {
  const node = element("div", { class: "picture" });
  const show = async () => {
    const local = localFiles.get(file.id);
    const canvas = local ? await drawPreview(local) : null;
    const hasRegions = report.detectors.some((detector) => detector.regions.length > 0);
    const parts = [];
    if (canvas || hasRegions) parts.push(createStage({ name: file.name, canvas, report, layers, viewport }));
    if (local && !canvas) {
      parts.push(element("p", { class: "muted" }, "This browser can't display this image format, so the regions are shown without the picture."));
    } else if (!local) {
      parts.push(pickAgain(file, show));
    }
    node.replaceChildren(...parts);
    // Places the new picture where the others are.
    viewport.set(viewport.zoom, viewport.x, viewport.y);
  };
  show();
  return node;
}

function pickAgain(file, show) {
  const problem = element("p", { role: "alert", class: "problem", hidden: true });
  const input = element("input", {
    type: "file", accept: "image/*,.ppm,.pgm,.pnm,.bmp,.heic,.heif,.webp", "aria-label": `Pick ${file.name} to show it`,
    onchange: () => {
      const [picked] = input.files;
      if (!picked) return;
      if (picked.size !== file.size) {
        problem.textContent = "That's not the file that was analyzed: its size is different.";
        problem.hidden = false;
        return;
      }
      localFiles.set(file.id, picked);
      show();
    },
  });
  return element("div", {},
    element("p", { class: "muted" }, "The server doesn't keep pictures, and this page no longer has this one. Pick the file again to see it here; it isn't uploaded."),
    input, problem);
}
