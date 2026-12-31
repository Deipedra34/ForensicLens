#!/usr/bin/env bash
# Runs every `forensiclens-cli` example in README.md's "CLI usage" block,
# exactly as written, against real files, and fails if any of them fails.
#
# The examples name files like photo.jpg, screenshot.png and photos/; this
# sets them up in a scratch directory from the decoder fixtures in
# Tests/DecoderFixtures, so each command runs on the kind of file it
# names. HEIF/HEIC and WebP examples are skipped when this build can't
# decode those formats (libheif/libwebp aren't installed).
#
# Usage: scripts/readme-examples.sh [path/to/forensiclens-cli]
# Without an argument, it builds the CLI with `swift build` first.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ge 1 ]; then
  cli="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
else
  (cd "$root" && swift build --product forensiclens-cli >&2)
  cli="$(cd "$root" && swift build --show-bin-path)/forensiclens-cli"
fi
fixtures="$root/Tests/DecoderFixtures"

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

# The example block runs from its first comment to the closing fence.
commands="$(awk '/^# Full combined report, plain text$/ { inside = 1 } inside && /^```/ { exit } inside && /^forensiclens-cli / { print }' "$root/README.md")"
[ -n "$commands" ] || { echo "No CLI examples found in README.md" >&2; exit 1; }

failures=0
ran=0
while IFS= read -r line; do
  case "$line" in
    *.HEIC*|*.heic*) [ "$heif" = yes ] || { echo "skip (no libheif): $line"; continue; } ;;
    *.webp*) [ "$webp" = yes ] || { echo "skip (no libwebp): $line"; continue; } ;;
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
    echo "FAILED (exit $status): $line"
    sed 's/^/    /' "$work/err.txt" | tail -n 20
    failures=$((failures + 1))
  fi
  ran=$((ran + 1))
done <<<"$commands"

# What the examples promise to write.
for file in report.json photo-report.html reports/index.html; do
  [ -s "$file" ] || { echo "FAILED: $file was not written"; failures=$((failures + 1)); }
done

echo "$ran README examples run, $failures failed"
[ "$failures" -eq 0 ]
