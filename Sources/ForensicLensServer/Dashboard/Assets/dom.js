// Building the page from DOM nodes. Text always becomes a text node, so
// markup in a file name, a note or a plugin's finding is shown as typed.

const svgNamespace = "http://www.w3.org/2000/svg";

/// element("button", { type: "button", onclick: save }, "Save")
///
/// `on...` properties are listeners, `style` is an object of style
/// properties, `true` and `false` set and leave out an attribute, and
/// anything else is an attribute.
export function element(name, attributes = {}, ...children) {
  return fill(document.createElement(name), attributes, children);
}

export function svgElement(name, attributes = {}, ...children) {
  return fill(document.createElementNS(svgNamespace, name), attributes, children);
}

function fill(node, attributes, children) {
  for (const [name, value] of Object.entries(attributes)) {
    if (value === undefined || value === null || value === false) continue;
    if (name.startsWith("on")) {
      node.addEventListener(name.slice(2), value);
    } else if (name === "style") {
      for (const [property, setting] of Object.entries(value)) node.style.setProperty(property, setting);
    } else {
      node.setAttribute(name, value === true ? "" : String(value));
    }
  }
  node.append(...children.flat().filter((child) => child !== null && child !== undefined && child !== false));
  return node;
}

/// Says something to screen readers without moving the focus.
export function announce(text) {
  document.getElementById("announcer").textContent = text;
}
