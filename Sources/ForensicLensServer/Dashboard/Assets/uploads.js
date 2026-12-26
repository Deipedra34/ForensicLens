// Sending files, one at a time. A file that can't be sent is listed with
// the reason, and the rest carry on.

import { api, APIError } from "./api.js";
import { formatSize } from "./format.js";

/// The files this page sent, by their id in the batch, for previews. They
/// stay on this computer: the server deletes its copy after the analysis,
/// so this is the only one left to show.
export const localFiles = new Map();

export class Uploader {
  /// `onChange` is called when the progress or the refused files change,
  /// `onAdded` after each file the server accepted, and `onKeyNeeded`
  /// returns a promise for when the user has entered an API key.
  constructor({ onChange, onAdded, onKeyNeeded }) {
    this.onChange = onChange;
    this.onAdded = onAdded;
    this.onKeyNeeded = onKeyNeeded;
    this.waiting = [];
    this.refused = [];
    this.progress = null;
    this.total = 0;
    this.sent = 0;
    this.busy = false;
  }

  /// Queues `files` for `batch`, whose server accepts at most `limits`, and
  /// which already holds `fileCount`.
  add(files, batch, limits, fileCount) {
    let room = limits.maxFiles - fileCount - this.waiting.length - (this.busy ? 1 : 0);
    for (const file of files) {
      if (room <= 0) {
        this.refuse(file, `The batch is full: this server accepts ${limits.maxFiles} files in one. Start another batch for it.`);
      } else if (file.size > limits.maxUploadBytes) {
        this.refuse(file, `It's ${formatSize(file.size)}, over this server's limit of ${formatSize(limits.maxUploadBytes)}.`);
      } else {
        this.waiting.push({ file, batch });
        this.total += 1;
        room -= 1;
      }
    }
    this.onChange();
    this.run();
  }

  refuse(file, reason) {
    this.refused.push({ name: file.name, reason });
  }

  dismissRefused() {
    this.refused = [];
    this.onChange();
  }

  async run() {
    if (this.busy) return;
    this.busy = true;
    while (this.waiting.length > 0) {
      const { file, batch } = this.waiting.shift();
      this.sent += 1;
      try {
        const added = await this.send(file, batch);
        localFiles.set(added.id, file);
        this.onAdded(batch);
      } catch (error) {
        this.refuse(file, error.message);
      }
      this.onChange();
    }
    this.busy = false;
    this.progress = null;
    this.total = 0;
    this.sent = 0;
    this.onChange();
  }

  async send(file, batch) {
    for (;;) {
      this.report(`Waiting for room in the queue to send ${file.name}`);
      await this.waitForRoom();
      this.report(`Sending ${file.name}`);
      try {
        return await api.addFile(batch, file);
      } catch (error) {
        if (error instanceof APIError && error.code === "unauthorized") {
          await this.onKeyNeeded();
        } else if (error instanceof APIError && error.code === "queue_full") {
          await pause(1000);
        } else {
          throw error;
        }
      }
    }
  }

  /// Asks before sending, so a big file isn't uploaded only to be turned away.
  async waitForRoom() {
    for (;;) {
      const { queue } = await api.health();
      if (queue.running < queue.workerCount || queue.queued < queue.capacity) return;
      await pause(500);
    }
  }

  report(text) {
    this.progress = `${text} (${this.sent} of ${this.total})`;
    this.onChange();
  }
}

const pause = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));
