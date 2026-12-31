#!/usr/bin/env bash
# Runs every `forensiclens-cli` example in README.md's "CLI usage" block
# and every `forensiclens-eval` example under "Evaluation", exactly as
# written, against real files, and fails if any of them fails.
#
# The examples name files like photo.jpg, screenshot.png and photos/; this
# sets them up in a scratch directory from the decoder fixtures in
# Tests/DecoderFixtures, so each command runs on the kind of file it
# names. HEIF/HEIC and WebP examples are skipped when this build can't
# decode those formats (libheif/libwebp aren't installed).
#
# The evaluation examples run on a stand-in for CASIA v2.0 laid out the
# same way (Au_/Tp_ JPEGs and BMPs), prepared with the README's own copy
# commands and manifest loop. The ImageMagick step for CASIA's TIFFs runs
# only if `magick` is installed.
#
# Usage: scripts/readme-examples.sh [path/to/forensiclens-cli]
# Without an argument, it builds the CLI and the eval tool with
# `swift build` first; with one, forensiclens-eval is expected next to it.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ge 1 ]; then
  cli="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
else
  (cd "$root" && swift build --product forensiclens-cli >&2 && swift build --product forensiclens-eval >&2)
  cli="$(cd "$root" && swift build --show-bin-path)/forensiclens-cli"
fi
eval_tool="$(dirname "$cli")/forensiclens-eval"
fixtures="$root/Tests/DecoderFixtures"

# Reports a failure; on GitHub Actions also as an error annotation, with
# the end of the command's stderr, so it shows on the run page.
fail() {
  local message="$1" details="${2:-}"
  echo "FAILED: $message"
  [ -n "$details" ] && sed 's/^/    /' <<<"$details"
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    local text="$message"
    [ -n "$details" ] && text+=$'\n'"$details"
    text="${text//'%'/'%25'}"
    text="${text//$'\r'/'%0D'}"
    text="${text//$'\n'/'%0A'}"
    echo "::error title=README example failed::$text"
  fi
  failures=$((failures + 1))
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

# A 24-bit BMP from a binary PPM, for the BMP examples.
ppm_to_bmp() {
  python3 - "$1" "$2" <<'EOF'
import struct, sys
data = open(sys.argv[1], "rb").read()
fields, offset = [], 0
while len(fields) < 4:
    while data[offset:offset + 1].isspace():
        offset += 1
    end = offset
    while not data[end:end + 1].isspace():
        end += 1
    fields.append(data[offset:end])
    offset = end
offset += 1
width, height = int(fields[1]), int(fields[2])
pixels = data[offset:offset + width * height * 3]
row_size = (width * 3 + 3) & ~3
rows = []
for y in range(height - 1, -1, -1):
    row = bytearray()
    for x in range(width):
        r, g, b = pixels[(y * width + x) * 3:(y * width + x) * 3 + 3]
        row += bytes((b, g, r))
    rows.append(bytes(row) + b"\0" * (row_size - width * 3))
body = b"".join(rows)
header = struct.pack("<2sIHHI", b"BM", 54 + len(body), 0, 0, 54)
info = struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0, len(body), 2835, 2835, 0, 0)
open(sys.argv[2], "wb").write(header + info + body)
EOF
}

cp "$fixtures/scenes/clean.jpg" photo.jpg
cp "$fixtures/scenes/cloned.jpg" camera-photo.jpg
cp "$fixtures/scenes/spliced.jpg" large-photo.jpg
cp "$fixtures/png/rgb-8.png" screenshot.png
cp "$fixtures/jpeg/color-444-q90.ppm" photo.ppm
ppm_to_bmp "$fixtures/jpeg/color-444-q90.ppm" photo.bmp
ppm_to_bmp "$fixtures/jpeg/sampling-mixed.ppm" render.bmp
mkdir camera-reference
cp "$fixtures/scenes/"*.jpg camera-reference/
mkdir -p photos/nested
cp "$fixtures/scenes/"*.jpg photos/
cp "$fixtures/png/rgb-8.png" "$fixtures/png/gray-16.png" photos/
cp photo.bmp photo.ppm photos/
cp "$fixtures/jpeg/color-420-q90.jpg" "$fixtures/jpeg/unsupported/cmyk.jpg" photos/nested/
cp "$fixtures/scenes/clean.jpg" new-1.jpg
cp "$fixtures/scenes/spliced.jpg" new-2.jpg
cat > strict.yaml <<'EOF'
ela:
  errorThreshold: 24
decoding:
  jpegPixels: true
EOF

formats="$("$cli" formats)"
heif=yes; webp=yes
grep -q "^HEIF/HEIC .*NOT AVAILABLE" <<<"$formats" && heif=no
grep -q "^WebP .*NOT AVAILABLE" <<<"$formats" && webp=no
# Where the codecs are installed, the HEIC and WebP examples need files of
# their own; ImageMagick writes them if it can, otherwise they're skipped.
if command -v magick >/dev/null; then
  [ "$heif" = yes ] && { magick photo.bmp IMG_0001.HEIC 2>/dev/null || true; }
  [ "$webp" = yes ] && { magick photo.bmp image.webp 2>/dev/null || true; }
fi
[ -s IMG_0001.HEIC ] || heif=no
[ -s image.webp ] || webp=no

# The example block runs from its first comment to the closing fence.
commands="$(awk '/^# Full combined report, plain text$/ { inside = 1 } inside && /^```/ { exit } inside && /^forensiclens-cli / { print }' "$root/README.md")"
[ -n "$commands" ] || { echo "No CLI examples found in README.md" >&2; exit 1; }

failures=0
ran=0
while IFS= read -r line; do
  case "$line" in
    *.HEIC*|*.heic*) [ "$heif" = yes ] || { echo "skip (no libheif, or no way to write a HEIC file here): $line"; continue; } ;;
    *.webp*) [ "$webp" = yes ] || { echo "skip (no libwebp, or no way to write a WebP file here): $line"; continue; } ;;
  esac
  # Word splitting is what the README's shell would do too; none of the
  # examples quote anything.
  read -r -a words <<<"$line"
  set +e
  "$cli" "${words[@]:1}" >"$work/out.txt" 2>"$work/err.txt"
  status=$?
  set -e
  allowed="0"
  # --fail-threshold exits 2 when an image reaches the threshold.
  [[ "$line" == *--fail-threshold* ]] && allowed="0 2"
  if [[ " $allowed " == *" $status "* ]]; then
    echo "ok (exit $status): $line"
  else
    fail "(exit $status) $line" "$(tail -n 20 "$work/err.txt")"
  fi
  ran=$((ran + 1))
done <<<"$commands"

# Evaluation: a small CASIA2-shaped dataset, prepared as the README says.
mkdir -p CASIA2/Au CASIA2/Tp
cp "$fixtures/scenes/clean.jpg" CASIA2/Au/Au_nat_00001.jpg
cp "$fixtures/jpeg/color-420-q90.jpg" CASIA2/Au/Au_arc_00002.jpg
cp photo.bmp CASIA2/Au/Au_ani_00003.bmp
cp "$fixtures/scenes/cloned.jpg" CASIA2/Tp/Tp_S_NNN_S_N_nat00001_nat00001_00001.jpg
cp "$fixtures/scenes/spliced.jpg" CASIA2/Tp/Tp_D_NNN_M_N_nat00001_arc00002_00002.jpg
# The README's preparation block. With ImageMagick installed, the stand-in
# gets a TIFF for its conversion step to work on, as CASIA has; without
# it, that step is left out.
preparation="$(awk '/^mkdir -p casia2-prepared/ { inside = 1 } inside && /^```/ { exit } inside { print }' "$root/README.md")"
[ -n "$preparation" ] || { echo "No CASIA preparation block found in README.md" >&2; exit 1; }
if command -v magick >/dev/null; then
  magick photo.bmp CASIA2/Tp/Tp_S_NNN_S_N_ani00003_ani00003_00003.tif
else
  preparation="$(grep -v '^magick ' <<<"$preparation")"
fi
output="$(bash -euo pipefail -c "$preparation" 2>&1)" || fail "the CASIA preparation commands" "$output"
mkdir casia2-flat
cp CASIA2/Au/* CASIA2/Tp/* casia2-flat/
manifest="$(awk '/^cd casia2-flat$/ { inside = 1 } inside && /^```/ { exit } inside { print }' "$root/README.md")"
[ -n "$manifest" ] || { echo "No manifest block found in README.md" >&2; exit 1; }
output="$(bash -eu -c "$manifest" 2>&1)" || fail "the manifest commands" "$output"
[ "$(grep -c ',authentic$' casia2-flat/manifest.csv)" = 3 ] && [ "$(grep -c ',tampered$' casia2-flat/manifest.csv)" = 2 ] \
  || fail "manifest.csv doesn't list 3 authentic and 2 tampered images" "$(cat casia2-flat/manifest.csv)"

# The evaluation examples, with continuation lines joined.
evaluations="$(awk '/^### Running it$/ { inside = 1 } inside && /^```$/ && seen { exit } inside && /^```sh$/ { seen = 1; next }
  seen && /^swift run -c release forensiclens-eval / { line = $0; while (line ~ /\\$/) { sub(/\\$/, "", line); getline more; line = line more } print line }' "$root/README.md")"
[ -n "$evaluations" ] || { echo "No forensiclens-eval examples found in README.md" >&2; exit 1; }
while IFS= read -r line; do
  read -r -a words <<<"$line"
  set +e
  # Drop "swift run -c release forensiclens-eval".
  "$eval_tool" "${words[@]:5}" >"$work/out.txt" 2>"$work/err.txt"
  status=$?
  set -e
  if [ "$status" -eq 0 ]; then
    echo "ok (exit 0): $line"
  else
    fail "(exit $status) $line" "$(tail -n 20 "$work/err.txt")"
  fi
  ran=$((ran + 1))
done <<<"$evaluations"

# What the examples promise to write.
for file in report.json photo-report.html reports/index.html eval.json sweep.csv sweep.json; do
  [ -s "$file" ] || fail "$file was not written"
done

echo "$ran README examples run, $failures failed"
[ "$failures" -eq 0 ]
