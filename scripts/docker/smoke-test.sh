#!/usr/bin/env bash
# Builds the forensiclens-server Docker image and checks that it works:
# the health check, synchronous analysis of an image, and an asynchronous
# video job analyzed with the image's own FFmpeg, and the review dashboard
# with a batch of both. Needs docker and curl.
#
#   scripts/docker/smoke-test.sh [image-tag]
set -euo pipefail

tag="${1:-forensiclens-server:smoke-test}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
container=""

cleanup() {
    if [ -n "$container" ]; then
        docker logs "$container" > "$work/server.log" 2>&1 || true
        docker rm -f "$container" > /dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    [ -f "$work/server.log" ] || docker logs "$container" >&2 || true
    exit 1
}

echo "==> Building $tag"
docker build -t "$tag" "$root"

echo "==> Starting the server"
container="$(docker run -d -p 127.0.0.1::8080 "$tag")"
port="$(docker port "$container" 8080/tcp | head -n 1 | sed 's/.*://')"
base="http://127.0.0.1:$port"

for _ in $(seq 1 60); do
    curl -fsS "$base/health" > "$work/health.json" 2> /dev/null && break
    sleep 1
done
grep -q '"status":"ok"' "$work/health.json" || fail "the health check never answered"
echo "    health: $(cat "$work/health.json")"

echo "==> Synchronous image analysis"
printf 'P6\n96 96\n255\n' > "$work/image.ppm"
head -c $((96 * 96 * 3)) /dev/urandom >> "$work/image.ppm"
status="$(curl -sS -o "$work/report.json" -w '%{http_code}' -F "file=@$work/image.ppm" "$base/analyze")"
[ "$status" = 200 ] || fail "POST /analyze answered $status: $(cat "$work/report.json")"
grep -q '"findings"' "$work/report.json" || fail "the image report has no findings"

echo "==> Unsupported upload"
echo "not media" > "$work/notes.txt"
status="$(curl -sS -o /dev/null -w '%{http_code}' -F "file=@$work/notes.txt" "$base/analyze")"
[ "$status" = 415 ] || fail "an unsupported upload answered $status, not 415"

echo "==> Asynchronous video job"
docker run --rm --entrypoint ffmpeg "$tag" -v error -f lavfi -i testsrc=duration=3:size=160x120:rate=24 \
    -c:v mpeg4 -q:v 4 -f matroska pipe:1 > "$work/clip.mkv"
status="$(curl -sS -o "$work/job.json" -w '%{http_code}' -F "file=@$work/clip.mkv" "$base/analyze/async")"
[ "$status" = 202 ] || fail "POST /analyze/async answered $status: $(cat "$work/job.json")"
job="$(sed -n 's/.*"statusURL":"\([^"]*\)".*/\1/p' "$work/job.json" | sed 's#\\/#/#g')"
[ -n "$job" ] || fail "no statusURL in $(cat "$work/job.json")"

for _ in $(seq 1 180); do
    curl -fsS "$base$job" > "$work/status.json"
    grep -q '"status":"complete"' "$work/status.json" && break
    grep -q '"status":"failed"' "$work/status.json" && fail "the video job failed: $(cat "$work/status.json")"
    sleep 1
done
grep -q '"status":"complete"' "$work/status.json" || fail "the video job didn't finish: $(cat "$work/status.json")"
status="$(curl -sS -o "$work/video.json" -w '%{http_code}' "$base$job/report")"
[ "$status" = 200 ] || fail "GET $job/report answered $status"
grep -q '"sampling"' "$work/video.json" || fail "the video report has no sampling section"

echo "==> Review dashboard"
curl -fsS -D "$work/headers.txt" "$base/dashboard" > "$work/dashboard.html"
grep -q 'review dashboard' "$work/dashboard.html" || fail "GET /dashboard isn't the dashboard"
grep -qi '^content-security-policy:' "$work/headers.txt" || fail "the dashboard has no security policy"
for file in $(sed -n 's#.*"/dashboard/\([^"]*\)".*#\1#p' "$work/dashboard.html"); do
    curl -fsS -o /dev/null "$base/dashboard/$file" || fail "the dashboard's $file isn't served"
done

echo "==> Batch of an image, a video and a corrupt image"
curl -fsS -X POST "$base/batches" > "$work/batch.json"
batch="$(sed -n 's/.*"batch":{[^}]*"id":"\([^"]*\)".*/\1/p' "$work/batch.json")"
[ -n "$batch" ] || fail "no batch id in $(cat "$work/batch.json")"
printf 'P6\n96 96\n255\nshort' > "$work/corrupt.ppm"
for file in image.ppm clip.mkv corrupt.ppm; do
    status="$(curl -sS -o "$work/file.json" -w '%{http_code}' -F "file=@$work/$file" "$base/batches/$batch/files")"
    [ "$status" = 202 ] || fail "adding $file to the batch answered $status: $(cat "$work/file.json")"
done
for _ in $(seq 1 180); do
    curl -fsS "$base/batches/$batch/export?format=csv" > "$work/batch.csv"
    grep -q '"queued"\|"running"' "$work/batch.csv" || break
    sleep 1
done
grep -q '^"image.ppm","image","complete"' "$work/batch.csv" || fail "the batch's image didn't finish: $(cat "$work/batch.csv")"
grep -q '^"clip.mkv","video","complete"' "$work/batch.csv" || fail "the batch's video didn't finish: $(cat "$work/batch.csv")"
grep -q '^"corrupt.ppm","image","failed"' "$work/batch.csv" || fail "the corrupt image didn't fail: $(cat "$work/batch.csv")"
status="$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H "Origin: http://evil.example" "$base/batches")"
[ "$status" = 403 ] || fail "a cross-site request answered $status, not 403"

echo "==> Unknown job"
status="$(curl -sS -o /dev/null -w '%{http_code}' "$base/jobs/00000000-0000-0000-0000-000000000000")"
[ "$status" = 404 ] || fail "an unknown job answered $status, not 404"

echo "PASS: the Docker image works"
