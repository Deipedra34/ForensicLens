#!/usr/bin/env python3
"""Tests the review dashboard in a real browser, against a real server.

    swift build --product forensiclens-server
    scripts/dashboard/browser-test.py [path/to/forensiclens-server]

Needs Python 3.8 or later and Chrome or Chromium (set CHROME if it isn't
found), and nothing else: no packages and no FFmpeg. Set SCREENSHOTS to a
folder to keep a picture of each view.
"""

import base64
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

from chrome import Page

ROOT = pathlib.Path(__file__).resolve().parents[2]
# Runs `window.pwned = true` if it's ever treated as markup. No slashes, so
# it's also a valid file name.
HOSTILE = "<img src=x onerror=window.pwned=true>"
VIDEO_BATCH = "11111111-1111-4111-8111-111111111111"
VIDEO_FILE = "22222222-2222-4222-8222-222222222222"


def noise_image(path, seed, size=48):
    state = seed
    pixels = bytearray()
    for _ in range(size * size * 3):
        state = (state * 1103515245 + 12345) & 0x7FFFFFFF
        pixels.append(state >> 16 & 0xFF)
    path.write_bytes(b"P6\n%d %d\n255\n" % (size, size) + bytes(pixels))


def keep_video_batch(directory):
    """A kept batch with an analyzed video, as if from an earlier run. Its
    detector is a plugin's, and everything a plugin can write is hostile."""
    ranges = [{"start": 2, "end": 4}, {"start": 7, "end": 7}]
    finding = {"analyzerID": "example.hostile", "score": 80, "summary": f"Summary {HOSTILE}",
               "indicators": [{"message": f"Indicator {HOSTILE}", "weight": 80, "timeRanges": ranges}]}
    skipped = {"analyzerID": "ela", "score": 0, "summary": "Not applicable to these frames", "indicators": []}
    report = {
        "file": "clip.mp4",
        "timeline": {"duration": 10, "segments": [], "samples": [{"sample": 0, "frameNumber": 0, "time": 0, "overallScore": 0, "flaggedAnalyzers": []}]},
        "report": {
            "overallScore": 80, "verdict": "likely manipulated", "findings": [skipped, finding],
            "explanation": {"headline": f"Headline {HOSTILE}", "summary": "Summary", "keyFindings": [{"text": f"Key {HOSTILE}", "analyzerIDs": [], "regions": []}],
                            "caveats": [], "walkthrough": [], "technicalAppendix": [], "verbosity": "standard"},
        },
    }
    detectors = [{"id": "ela", "name": "the re-save check (ELA)", "status": "notApplicable", "score": 0},
                 {"id": "example.hostile", "name": f"Detector {HOSTILE}", "status": "flagged", "score": 80}]
    batch = {
        "id": VIDEO_BATCH.upper(), "createdAt": "2020-01-01T00:00:00Z", "reviews": {},
        "files": [{"id": VIDEO_FILE.upper(), "name": "clip.mp4", "kind": "video", "size": 5, "status": "complete",
                   "submittedAt": "2020-01-01T00:00:00Z", "finishedAt": "2020-01-01T00:00:09Z",
                   "summary": {"score": 72.5, "verdict": "likely manipulated", "detectors": detectors}}],
    }
    (directory / "batches").mkdir(parents=True)
    (directory / "batches" / f"{VIDEO_BATCH}.json").write_text(json.dumps(batch))
    (directory / VIDEO_FILE).mkdir()
    (directory / VIDEO_FILE / "report.json").write_text(json.dumps(report))


class Dashboard:
    """The page under test, and the server behind it."""

    def __init__(self, server, work, arguments=(), environment=None):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        self.base = f"http://127.0.0.1:{port}"
        self.log = open(work / f"server-{port}.log", "w")
        self.process = subprocess.Popen([str(server), "--port", str(port), *map(str, arguments)], cwd=work, stdout=self.log,
                                        stderr=subprocess.STDOUT, env={**os.environ, **(environment or {})})
        for _ in range(100):
            try:
                urllib.request.urlopen(f"{self.base}/health").close()
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise SystemExit("the server didn't start")
        self.page = Page(tempfile.mkdtemp(dir=work))

    def close(self):
        self.page.close()
        self.process.terminate()
        self.process.wait()
        self.log.close()

    def text(self):
        return self.page.run("document.body.innerText")

    def click(self, text, within="document"):
        """Clicks the button whose text or label starts with `text`."""
        self.page.run(f"""(() => {{
            const button = [...{within}.querySelectorAll('button')].find((b) => (b.getAttribute('aria-label') ?? b.textContent).trim().startsWith({json.dumps(text)}));
            if (!button) throw new Error('no such button');
            if (button.disabled) throw new Error('the button is disabled');
            button.click();
        }})()""")

    def names(self):
        return self.page.run("[...document.querySelectorAll('.overview tbody th')].map((cell) => cell.textContent)")

    def check_safe(self):
        """Nothing hostile ran or became an element, and the browser had
        nothing to complain about."""
        assert self.page.run("window.pwned") is None, "injected markup ran"
        assert self.page.run("document.querySelectorAll('img, iframe, object, embed').length") == 0, "injected markup became an element"
        for event in self.page.events:
            if event["method"] == "Runtime.exceptionThrown":
                raise AssertionError(f"uncaught error: {event['params']}")
            if event["method"] == "Log.entryAdded" and event["params"]["entry"]["source"] == "security":
                raise AssertionError(f"blocked by the security policy: {event['params']}")

    def check_local(self):
        """Every request went to the server itself."""
        for event in self.page.events:
            if event["method"] == "Network.requestWillBeSent":
                url = event["params"]["request"]["url"]
                assert url.startswith((self.base, "about:", "blob:")), f"a request went to {url}"

    def screenshot(self, name):
        folder = os.environ.get("SCREENSHOTS")
        if folder:
            data = self.page.send("Page.captureScreenshot", captureBeyondViewport=True)["data"]
            pathlib.Path(folder, f"{name}.png").write_bytes(base64.b64decode(data))


def test_batch(dashboard, files):
    page = dashboard.page
    page.open(f"{dashboard.base}/dashboard")
    page.wait("document.querySelector('.overview caption')", "the overview")
    assert "supporting signals, not verdicts" in dashboard.text()
    dashboard.click("New batch")
    page.wait("document.querySelector('.overview caption')?.textContent === 'No files yet.'", "a new batch")

    page.pick_files("#file-input", files)
    page.wait(f"document.querySelectorAll('.overview tbody tr').length === {len(files)} && !document.querySelector('.overview .file-queued, .overview .file-running')",
              "every file to finish", timeout=60)
    dashboard.screenshot("overview")
    # The corrupt file and the one that isn't media failed; the rest didn't.
    assert page.run("document.querySelectorAll('.overview .file-failed').length") == 2
    assert page.run("document.querySelectorAll('.overview .file-complete').length") == len(files) - 2
    assert HOSTILE + ".ppm" in dashboard.names(), dashboard.names()
    # Most suspicious first: the forgery.
    assert dashboard.names()[0] == "copy-move.ppm", dashboard.names()
    dashboard.check_safe()


def test_sorting_and_filtering(dashboard, count):
    page = dashboard.page
    dashboard.click("File")
    page.wait("document.querySelector('[aria-sort=ascending]')?.textContent.startsWith('File')", "sorting by name")
    page.wait("document.querySelector('.overview tbody th').textContent.startsWith('<img')", "the first name first")
    names = dashboard.names()
    assert len(names) == count
    dashboard.click("File")
    page.wait("document.querySelector('[aria-sort=descending]')?.textContent.startsWith('File')", "the other direction")
    page.wait(f"document.querySelector('.overview tbody th').textContent === {json.dumps(names[-1])}", "the last name first")

    page.run("(() => { const s = document.getElementById('filter-detector'); s.value = 'clone'; s.dispatchEvent(new Event('change')); })()")
    page.wait("document.querySelectorAll('.overview tbody tr').length === 1", "the detector filter")
    assert dashboard.names() == ["copy-move.ppm"]
    dashboard.click("Clear filters")
    page.wait(f"document.querySelectorAll('.overview tbody tr').length === {count}", "every file again")


def test_file_page(dashboard):
    page = dashboard.page
    dashboard.click("copy-move.ppm")
    page.wait("document.querySelector('.stage canvas') && document.querySelector('.region')", "the picture with its regions")
    assert page.run("document.activeElement.id") == "file-title", "the focus didn't move to the file"
    assert "Not applicable" in dashboard.text(), "detectors that don't apply aren't shown as such"
    dashboard.screenshot("file")

    visible = "[...document.querySelectorAll('.stage g')].filter((g) => g.style.display !== 'none').length"
    layers = page.run(visible)
    page.run("document.querySelector('.toggles input').click()")
    assert page.run(visible) == layers - 1, "the toggle didn't hide a layer"

    # Zooming with the keyboard.
    page.run("document.querySelector('.stage').focus()")
    page.press("+", "Equal", "+")
    assert page.run("document.querySelector('.zoom output').textContent") == "150%"

    page.run(f"document.getElementById('review-note').value = {json.dumps('=1+1 ' + HOSTILE)}")
    page.run("document.querySelector('input[value=needsAttention]').click()")
    dashboard.click("Save review")
    page.wait("document.body.innerText.includes('Last saved')", "the review to be saved")
    dashboard.click("Back to the batch")
    page.wait("document.querySelector('.overview .review-needsAttention')", "the review in the overview")
    page.wait("document.activeElement.textContent === 'copy-move.ppm'", "the focus back on the file's row")
    dashboard.check_safe()


def test_comparison(dashboard):
    page = dashboard.page
    page.run("[...document.querySelectorAll('.overview tbody input')].slice(0, 3).forEach((box) => box.click())")
    dashboard.click("Compare 3 files")
    page.wait("document.querySelectorAll('.comparison .stage canvas').length === 3", "three pictures")
    page.wait("document.querySelector('.comparison').innerText.includes('=1+1 <img')", "the note as text")
    rows = page.run("[...document.querySelectorAll('.comparison tbody tr')].map((row) => row.children.length)")
    assert set(rows) == {4}, f"the rows don't line up: {rows}"

    # Zooming and moving one picture does the same in the others.
    page.run("document.querySelector('.comparison .stage').focus()")
    for _ in range(3):
        page.press("+", "Equal", "+")
    page.press("ArrowRight")
    # The point in the middle of each, as a fraction of the picture's width.
    centers = page.run("[...document.querySelectorAll('.stage-content')].map((c) => (c.parentElement.clientWidth / 2 - new DOMMatrix(c.style.transform).m41) / c.clientWidth)")
    assert max(centers) - min(centers) < 0.01 and centers[0] > 0.51, centers
    dashboard.screenshot("comparison")
    dashboard.check_safe()
    dashboard.click("Back to the batch")
    page.wait("document.querySelector('.overview tbody tr')", "the overview")


def test_kept_video(dashboard):
    page = dashboard.page
    page.open("about:blank")
    page.open(f"{dashboard.base}/dashboard#/{VIDEO_BATCH}/file/{VIDEO_FILE}")
    page.wait("document.querySelectorAll('.stretch').length === 2", "the timeline")
    text = dashboard.text()
    for part in ["Headline", "Key", "Summary", "Indicator", "Detector"]:
        assert f"{part} {HOSTILE}" in text, f"the plugin's {part.lower()} isn't shown as text"
    assert "0:02.0 to 0:04.0; 0:07.0" in text, "the timeline isn't there in words"
    dashboard.screenshot("video")
    dashboard.check_safe()
    dashboard.check_local()


def test_api_key(server, work):
    dashboard = Dashboard(server, work, environment={"FORENSICLENS_API_KEY": "right key"})
    page = dashboard.page
    try:
        page.open(f"{dashboard.base}/dashboard")
        page.wait("!document.getElementById('key-form').hidden", "the key form")
        for key in ["wrong", "right key"]:
            page.run(f"document.getElementById('key-input').value = '{key}'")
            dashboard.click("Continue")
            if key == "wrong":
                page.wait("document.body.innerText.includes(\"didn't accept that key\")", "the wrong key to be refused")
        page.wait("document.querySelector('.overview caption')", "the overview")
        assert page.run("localStorage.length + sessionStorage.length + document.cookie.length") == 0, "the key was stored"
        # The dashboard's own origin passes the cross-site check.
        status = page.run("fetch('/batches', { method: 'POST', headers: { 'X-API-Key': 'right key' } }).then((r) => r.status)")
        assert status == 201, status
    finally:
        dashboard.close()


def main():
    server = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / ".build/debug/forensiclens-server").resolve()
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) if sys.version_info >= (3, 10) else tempfile.TemporaryDirectory() as folder:
        work = pathlib.Path(folder)
        samples = work / "samples"
        samples.mkdir()
        names = [HOSTILE + ".ppm", "photo 1.ppm"]
        for seed, name in enumerate(names, start=1):
            noise_image(samples / name, seed)
        (samples / "copy-move.ppm").write_bytes((ROOT / "web/samples/copy-move.ppm").read_bytes())
        (samples / "corrupt.ppm").write_bytes(b"P6\n64 64\n255\nshort")
        (samples / "notes.txt").write_text("not media")
        files = sorted(samples.iterdir())
        keep_video_batch(work / "kept")

        dashboard = Dashboard(server, work, ["--persist-dir", work / "kept"])
        try:
            for name, test in [
                ("a mixed batch with failures and a hostile name", lambda: test_batch(dashboard, files)),
                ("sorting and filtering", lambda: test_sorting_and_filtering(dashboard, len(files))),
                ("the file page, its overlay and the review", lambda: test_file_page(dashboard)),
                ("the comparison and its synchronized pictures", lambda: test_comparison(dashboard)),
                ("a kept video with hostile plugin output", lambda: test_kept_video(dashboard)),
                ("the API key", lambda: test_api_key(server, work)),
            ]:
                test()
                print(f"ok: {name}")
        finally:
            dashboard.close()
    print("PASS: the dashboard works in the browser")


if __name__ == "__main__":
    main()
