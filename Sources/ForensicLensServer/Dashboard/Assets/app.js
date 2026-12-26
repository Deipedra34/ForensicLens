// The review dashboard. Everything it shows from a file, a note or a
// detector goes in through textContent, never as HTML; the page's security
// policy makes the browser refuse anything else.
//
// The address says what's shown: #/<batch>, #/<batch>/file/<file> or
// #/<batch>/compare/<file>,<file>. So the browser's back button
// works, and a page can be reloaded.

import { api, APIError, setAPIKey } from "./api.js";
import { BatchHeader, chooseBatch } from "./batch-view.js";
import { ComparePage } from "./compare.js";
import { announce, element } from "./dom.js";
import { FilePage } from "./file-page.js";
import { Filters } from "./filters.js";
import { nextSort, OverviewTable } from "./table.js";
import { Uploader } from "./uploads.js";

const $ = (id) => document.getElementById(id);

const state = {
  batchID: null,
  /// The file whose page is open, if one is.
  fileID: null,
  /// The files being compared, if any are.
  compared: [],
  /// The last answer for the open batch.
  batch: null,
  /// How the overview is sorted and filtered, as the API's query parameters.
  query: { sort: "score", order: "desc" },
};

const uploader = new Uploader({
  onChange: () => header.showUploads(uploader),
  onAdded: (batch) => {
    if (batch === state.batchID) refresh();
  },
  onKeyNeeded: () => askForKey(),
});

const header = new BatchHeader({
  addFiles: (files) => {
    if (state.batch) uploader.add(files, state.batchID, state.batch.limits, state.batch.batch.fileCount);
  },
  openBatch: (id) => { location.hash = `#/${id}`; },
  newBatch: () => attempt(async () => { location.hash = `#/${(await api.createBatch()).batch.id}`; }),
  exportBatch: (format) => attempt(() => download(format)),
  dismissRefused: () => uploader.dismissRefused(),
});

const table = new OverviewTable({
  open: (file) => { location.hash = `#/${state.batchID}/file/${file}`; },
  compare: (files) => { location.hash = `#/${state.batchID}/compare/${files.join(",")}`; },
  sort: (key) => {
    state.query = nextSort(state.query, key);
    refresh();
  },
});

const filePage = new FilePage({
  back: () => { location.hash = `#/${state.batchID}`; },
  open: (file) => { location.hash = `#/${state.batchID}/file/${file}`; },
  changed: () => refresh(),
});

const comparePage = new ComparePage({
  back: () => { location.hash = `#/${state.batchID}`; },
  open: (file) => { location.hash = `#/${state.batchID}/file/${file}`; },
});

const filters = new Filters((filter) => {
  state.query = { ...state.query, ...filter };
  refresh();
});

// MARK: - Errors and the API key

function showMessage(text) {
  $("message").textContent = text;
  $("message").hidden = text === "";
}

/// Runs `action`, asking for the API key if the server wants one and
/// showing any other error.
async function attempt(action) {
  for (;;) {
    try {
      await action();
      return;
    } catch (error) {
      if (error instanceof APIError && error.code === "unauthorized") {
        await askForKey();
      } else if (error instanceof APIError && error.code === "batch_not_found" && state.batch) {
        // It expired while it was open. `route` says so and moves on.
        state.batch = null;
        await route();
        return;
      } else {
        showMessage(error.message);
        if (!(error instanceof APIError)) throw error;
        return;
      }
    }
  }
}

let keyRequest = null;
let keyWasGiven = false;

/// Shows the key form; everyone waiting for a key shares one.
function askForKey() {
  keyRequest ??= new Promise((resolve) => {
    if (keyWasGiven) showMessage("The server didn't accept that key.");
    $("view").hidden = true;
    $("key-form").hidden = false;
    $("key-input").focus();
    $("key-form").addEventListener("submit", (event) => {
      event.preventDefault();
      setAPIKey($("key-input").value);
      $("key-input").value = "";
      keyWasGiven = true;
      showMessage("");
      $("key-form").hidden = true;
      $("view").hidden = false;
      keyRequest = null;
      resolve();
    }, { once: true });
  });
  return keyRequest;
}

/// Saves the whole batch, whatever the filters are, with every review.
async function download(format) {
  const { blob, name } = await api.exportFile(state.batchID, format);
  const url = URL.createObjectURL(blob);
  element("a", { href: url, download: name }).click();
  // The browser may still be reading it right after the click.
  setTimeout(() => URL.revokeObjectURL(url), 60000);
  announce(`Exported ${name}`);
}

// MARK: - Showing the batch

async function open(batchID, fileID, compared) {
  if (state.batchID !== batchID) {
    state.batchID = batchID;
    state.batch = null;
    filters.clear();
    table.clearSelection();
  }
  const returning = state.fileID && !fileID ? state.fileID : null;
  state.fileID = fileID ?? null;
  state.compared = compared;
  filePage.forget();
  comparePage.forget();
  if (compared.length > 0) {
    comparePage.node.replaceChildren();
    $("view").replaceChildren(comparePage.node);
  } else if (fileID) {
    filePage.node.replaceChildren();
    $("view").replaceChildren(filePage.node);
  } else {
    $("view").replaceChildren(header.node, filters.node, table.node);
  }
  await refresh();
  // Coming back from a file, the focus goes back to its row.
  if (returning) table.focus(returning);
}

let timer = null;
let latestRefresh = 0;

/// Fetches the open batch and shows it, then again soon while files are
/// being analyzed, and now and then after that to notice it expiring.
async function refresh() {
  clearTimeout(timer);
  // An answer that arrives after a newer request was made is out of date.
  const run = ++latestRefresh;
  const batchID = state.batchID;
  if (!batchID) return;
  await attempt(async () => {
    const [batch, batches] = await Promise.all([api.batch(batchID, state.query), api.batches()]);
    if (run !== latestRefresh) return;
    state.batch = batch;
    header.showBatches(batches, batchID);
    header.showBatch(batch);
    filters.showDetectors(batch.detectors);
    table.show(batch, state.query);
    if (state.fileID || state.compared.length > 0) await showPage(batch);
  });
  if (run !== latestRefresh) return;
  const unfinished = state.batch && state.batch.batch.finishedCount < state.batch.batch.fileCount;
  clearTimeout(timer);
  timer = setTimeout(refresh, unfinished ? 1000 : 10000);
}

/// The open files come from the whole batch: the filters may hide them.
async function showPage(shown) {
  const { files } = Object.keys(state.query).length > 2 ? await api.batch(state.batchID, { sort: state.query.sort, order: state.query.order }) : shown;
  if (state.compared.length > 0) {
    const compared = state.compared.map((id) => files.find((file) => file.id === id)).filter((file) => file?.status === "complete");
    if (compared.length >= 2) await comparePage.show(state.batchID, compared);
    else showMessage("There are fewer than two analyzed files to compare here.");
    return;
  }
  const file = files.find(({ id }) => id === state.fileID);
  if (!file) {
    showMessage("That file isn't in this batch.");
    return;
  }
  await filePage.show(state.batchID, file, shown.files);
}

async function route() {
  showMessage("");
  const [batchID, page, argument] = location.hash.replace(/^#\//, "").split("/");
  await attempt(async () => {
    const id = await chooseBatch(batchID);
    if (id !== batchID) {
      if (batchID) showMessage("That batch is gone: it expired, or the server was restarted. Showing another one.");
      history.replaceState(null, "", `#/${id}`);
    }
    const sameBatch = id === batchID;
    await open(id, sameBatch && page === "file" ? argument : null, sameBatch && page === "compare" ? (argument ?? "").split(",") : []);
  });
}

// A file dropped beside the drop zone would otherwise replace the page.
for (const name of ["dragover", "drop"]) {
  window.addEventListener(name, (event) => event.preventDefault());
}
window.addEventListener("hashchange", route);
route();
