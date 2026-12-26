// The review dashboard. Everything it shows from a file, a note or a
// detector goes in through textContent, never as HTML; the page's security
// policy makes the browser refuse anything else.
//
// The address says what's shown: #/<batch>. So the browser's back button
// works, and a page can be reloaded.

import { api, APIError, setAPIKey } from "./api.js";
import { BatchHeader, chooseBatch } from "./batch-view.js";
import { Uploader } from "./uploads.js";

const $ = (id) => document.getElementById(id);

const state = {
  batchID: null,
  /// The last answer for the open batch.
  batch: null,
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
  dismissRefused: () => uploader.dismissRefused(),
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
      } else {
        showMessage(error.message);
        if (!(error instanceof APIError)) throw error;
        return;
      }
    }
  }
}

let keyRequest = null;

/// Shows the key form; everyone waiting for a key shares one.
function askForKey() {
  keyRequest ??= new Promise((resolve) => {
    $("view").hidden = true;
    $("key-form").hidden = false;
    $("key-input").focus();
    $("key-form").addEventListener("submit", (event) => {
      event.preventDefault();
      setAPIKey($("key-input").value);
      $("key-input").value = "";
      $("key-form").hidden = true;
      $("view").hidden = false;
      keyRequest = null;
      resolve();
    }, { once: true });
  });
  return keyRequest;
}

// MARK: - Showing the batch

async function open(batchID) {
  if (state.batchID !== batchID) {
    state.batchID = batchID;
    state.batch = null;
  }
  $("view").replaceChildren(header.node);
  await refresh();
}

let timer = null;

/// Fetches the open batch and shows it, then again soon while files are
/// being analyzed, and now and then after that to notice it expiring.
async function refresh() {
  clearTimeout(timer);
  const batchID = state.batchID;
  if (!batchID) return;
  await attempt(async () => {
    const [batch, batches] = await Promise.all([api.batch(batchID, {}), api.batches()]);
    if (batchID !== state.batchID) return;
    state.batch = batch;
    header.showBatches(batches, batchID);
    header.showBatch(batch);
  });
  if (batchID !== state.batchID) return;
  const unfinished = state.batch && state.batch.batch.finishedCount < state.batch.batch.fileCount;
  clearTimeout(timer);
  timer = setTimeout(refresh, unfinished ? 1000 : 10000);
}

async function route() {
  showMessage("");
  const [batchID] = location.hash.replace(/^#\//, "").split("/");
  await attempt(async () => {
    const id = await chooseBatch(batchID);
    if (id !== batchID) {
      if (batchID) showMessage("That batch is gone: it expired, or the server was restarted. Showing another one.");
      history.replaceState(null, "", `#/${id}`);
    }
    await open(id);
  });
}

// A file dropped beside the drop zone would otherwise replace the page.
for (const name of ["dragover", "drop"]) {
  window.addEventListener(name, (event) => event.preventDefault());
}
window.addEventListener("hashchange", route);
route();
