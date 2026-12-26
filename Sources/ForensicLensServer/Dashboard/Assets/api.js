// Talking to the server. The API key lives in this module's memory only:
// it isn't written to storage or put in a URL.

let apiKey = null;

export function setAPIKey(key) {
  apiKey = key;
}

/// An error answer: `code` is the API's stable code, `message` is for people.
export class APIError extends Error {
  constructor(status, code, message, retryAfter) {
    super(message);
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
  }
}

async function send(path, options = {}) {
  const headers = new Headers(options.headers);
  if (apiKey !== null) headers.set("X-API-Key", apiKey);
  let response;
  try {
    response = await fetch(path, { ...options, headers, cache: "no-store", credentials: "omit" });
  } catch {
    throw new APIError(0, "unreachable", "The server didn't answer, or the file couldn't be read. Check that forensiclens-server is still running.");
  }
  if (response.ok) return response;
  let detail = {};
  try {
    detail = (await response.json()).error ?? {};
  } catch {
    // Not the API's own error body; the status has to do.
  }
  throw new APIError(response.status, detail.code ?? "error", detail.message ?? `The server answered ${response.status}.`,
    Number(response.headers.get("Retry-After")) || null);
}

const batchPath = (batch) => `/batches/${encodeURIComponent(batch)}`;
const filePath = (batch, file) => `${batchPath(batch)}/files/${encodeURIComponent(file)}`;

export const api = {
  health: async () => (await send("/health")).json(),
  batches: async () => (await (await send("/batches")).json()).batches,
  createBatch: async () => (await send("/batches", { method: "POST" })).json(),
  batch: async (batch, query) => (await send(`${batchPath(batch)}?${new URLSearchParams(query)}`)).json(),
  report: async (batch, file) => (await send(`${filePath(batch, file)}/report`)).json(),

  addFile: async (batch, file) => {
    const form = new FormData();
    form.append("file", file, file.name);
    return (await send(`${batchPath(batch)}/files`, { method: "POST", body: form })).json();
  },

  review: async (batch, file, status, note) => (await (await send(`${filePath(batch, file)}/review`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ status, note }),
  })).json()).review,

  /// Fetched rather than linked to, since a link can't send the API key.
  exportFile: async (batch, format) => {
    const response = await send(`${batchPath(batch)}/export?format=${encodeURIComponent(format)}`);
    return { blob: await response.blob(), name: `forensiclens-batch-${batch.slice(0, 8)}.${format}` };
  },
};
