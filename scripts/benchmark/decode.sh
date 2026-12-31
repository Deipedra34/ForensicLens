#!/usr/bin/env bash
# Times the JPEG and PNG decoders on 12- and 24-megapixel images and
# measures each decode's peak memory, printing a Markdown table (and
# appending it to the GitHub Actions job summary when run there).
#
#   scripts/benchmark/decode.sh
#
# Needs Linux (GNU time, for peak memory), Python 3 with Pillow, and a
# Swift toolchain. Builds forensiclens-benchmark in release mode first.
set -euo pipefail
cd "$(dirname "$0")/../.."

swift build -c release --product forensiclens-benchmark
images="$(mktemp -d)"
trap 'rm -rf "$images"' EXIT
python3 scripts/benchmark/make_decode_images.py "$images"

table="| File | Format | Size | Decode time | Peak memory |
|---|---|---|---|---|"
for file in "$images"/12mp-baseline.jpg "$images"/12mp-progressive.jpg "$images"/12mp.png \
            "$images"/24mp-baseline.jpg "$images"/24mp-progressive.jpg "$images"/24mp.png; do
  # GNU time reports the process's maximum resident set size in KiB.
  line="$(/usr/bin/time -f "%M" -o "$images/rss" .build/release/forensiclens-benchmark decode "$file")"
  IFS=$'\t' read -r name format dimensions megapixels timing <<<"$line"
  rss_kib="$(tail -n 1 "$images/rss")"
  bytes="$(stat -c %s "$file")"
  table+="
| $name ($((bytes / 1024 / 1024)) MiB) | $format | $dimensions, $megapixels | $timing | $((rss_kib / 1024)) MiB |"
done

echo "$table"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  { echo "### Decode benchmark ($(uname -m), $(nproc) cores)"; echo; echo "$table"; } >> "$GITHUB_STEP_SUMMARY"
fi
