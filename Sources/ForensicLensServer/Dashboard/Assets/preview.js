// Pictures to draw findings on. They come from the files picked in this
// page, never from the server, which doesn't keep them.

import { decodePortableAnymap } from "./pnm.js";

/// `file` drawn on a canvas, or `null` when this browser can't display it
/// (HEIC outside Safari, say).
export async function drawPreview(file) {
  const canvas = document.createElement("canvas");
  const context = canvas.getContext("2d");
  try {
    const decoded = decodePortableAnymap(new Uint8Array(await file.arrayBuffer()));
    if (decoded) {
      canvas.width = decoded.width;
      canvas.height = decoded.height;
      context.putImageData(new ImageData(decoded.rgba, decoded.width, decoded.height), 0, 0);
      return canvas;
    }
    // Regions are in the stored pixels' coordinates, so the camera's
    // rotation tag mustn't be applied.
    const bitmap = await createImageBitmap(file, { imageOrientation: "none" });
    canvas.width = bitmap.width;
    canvas.height = bitmap.height;
    context.drawImage(bitmap, 0, 0);
    bitmap.close();
    return canvas;
  } catch {
    return null;
  }
}
