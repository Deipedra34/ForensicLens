# Flat Regions: an example ForensicLens plugin

A complete, working plugin that shows every part of the plugin API. It has two detectors:

| Detector | Examines | Flags |
|---|---|---|
| `example.flatregions` | images, video frames | 16×16 blocks with no texture at all (luma standard deviation under 0.6), which a camera's sensor noise never leaves behind. Blocks near pure black or white are skipped, since clipping makes them flat in any photo. Reports each run of flat blocks as a region. |
| `example.clipping` | audio | Stretches where the waveform stays at full scale for three or more samples. Reports each stretch as a time range. |

Both are deliberately simple. They exist to show how regions, time ranges, "not applicable" and "not assessed" work, not to be strong detectors.

## Files

- [`Sources/FlatRegions.swift`](Sources/FlatRegions.swift): the two detectors, plus the `forensiclens_plugin_v1` entry point that registers them.
- [`forensiclens-plugin.json`](forensiclens-plugin.json): the manifest. ForensicLens reads and validates it before it loads any code. The manifest names the library, says which plugin API version the plugin targets, and lists the detectors. For each detector it gives the inputs, the wording used in reports, and the calibration (evidence family, reliability, score ceiling).

## Build and install

The example is a product of the ForensicLens package:

```bash
swift build -c release --product ExampleFlatRegionsPlugin

mkdir -p ~/.forensiclens/plugins/flatregions
cp Examples/FlatRegionsPlugin/forensiclens-plugin.json ~/.forensiclens/plugins/flatregions/
cp .build/release/libExampleFlatRegionsPlugin.dylib ~/.forensiclens/plugins/flatregions/   # .so on Linux
```

Then check that it loaded:

```bash
forensiclens-cli detectors
forensiclens-cli report photo.png              # runs alongside the built-in checks
forensiclens-cli example.flatregions photo.png # runs on its own
forensiclens-cli report interview.wav --disable example.clipping
```

A plugin in its own package works the same way. It depends on the `ForensicLensPluginAPI` library product and nothing else, and builds a `.dynamic` library product. See [docs/writing-a-plugin.md](../../docs/writing-a-plugin.md).

## What a report shows

On a photo where a block of solid color was pasted in, the flat-region check's finding lists the untextured blocks as regions. The HTML report draws them, and they're counted toward the overall assessment with the reliability (0.35) and score ceiling (70) the manifest declares. Its narrative uses the manifest's wording: what the check "looks for", what a flag means, and the caveat.

On a recording, each clipped stretch becomes a time range on the report's timeline.
