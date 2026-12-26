// The reviewer's decision about a file. It's saved next to the analysis
// and changes nothing in it.

import { announce, element } from "./dom.js";
import { reviewStatuses } from "./format.js";

const maximumNoteLength = 2000;

/// `save(status, note)` stores the decision and returns what was stored.
export function reviewCard(file, save) {
  const saved = element("p", { class: "muted" });
  const problem = element("p", { role: "alert", class: "problem", hidden: true });
  const show = (review) => {
    saved.textContent = review.updatedAt ? `Last saved ${new Date(review.updatedAt).toLocaleString()}.` : "Not reviewed yet.";
  };
  const note = element("textarea", { id: "review-note", maxlength: maximumNoteLength });
  note.value = file.review.note;
  const choices = Object.entries(reviewStatuses).map(([status, [symbol, text]]) =>
    element("label", {}, element("input", { type: "radio", name: "review-status", value: status, checked: status === file.review.status }),
      element("span", { "aria-hidden": "true" }, ` ${symbol} `), text));
  const button = element("button", { type: "submit", class: "primary" }, "Save review");
  show(file.review);

  const form = element("form", {
    onsubmit: async (event) => {
      event.preventDefault();
      button.disabled = true;
      problem.hidden = true;
      try {
        show(await save(new FormData(form).get("review-status"), note.value));
        announce("Review saved");
      } catch (error) {
        problem.textContent = `The review wasn't saved. ${error.message}`;
        problem.hidden = false;
      }
      button.disabled = false;
    },
  },
  element("fieldset", { class: "choices" }, element("legend", {}, "Your decision"), choices),
  element("label", { for: "review-note" }, "Note (optional)"), note,
  element("div", { class: "row" }, button, saved), problem);
  return element("section", { class: "card", "aria-label": "Review" }, element("h2", {}, "Review"),
    element("p", { class: "muted" }, "Your decision is stored separately. It never changes the analysis or the score."), form);
}
