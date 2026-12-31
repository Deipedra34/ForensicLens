import Foundation
import ForensicLens
import ImageDecoding
import BenchmarkReporting

/// Measures how long each analyzer takes against a handful of synthetic
/// image sizes.
///
/// This is invoked by `scripts/benchmark/run.sh`, which just wraps
/// `swift run -c release forensiclens-benchmark` and forwards its
/// arguments -- in particular `--json <path>`, which the CI workflow
/// (`.github/workflows/benchmark.yml`) uses to get a machine-readable copy
/// of the results for `scripts/benchmark/update-readme.sh` to turn into
/// README.md's benchmark table. The `BenchmarkResult` / `BenchmarkReport`
/// types that JSON is encoded as live in the `BenchmarkReporting` library
/// target rather than here, so producer and consumer share one schema.
///
/// The images are generated in-process rather than read from disk (same
/// deterministic noise generator the test suite's fixtures use) so the
/// benchmark has no external inputs to manage and produces the same
/// workload every run.

// `forensiclens-benchmark decode <file>` times decoding instead.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "decode" {
    exit(try DecodeBenchmark.run(Array(CommandLine.arguments.dropFirst(2))))
}

/// A small, deterministic pseudo-random generator so repeated benchmark
/// runs measure the same workload instead of noise-dependent variance.
struct SeededGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func nextByte() -> UInt8 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return UInt8(truncatingIfNeeded: state >> 24)
    }
}

func makeNoiseImage(width: Int, height: Int) throws -> ImageData {
    var generator = SeededGenerator(seed: UInt64(width * 31 + height))
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    for i in 0..<pixels.count {
        pixels[i] = generator.nextByte()
    }
    let buffer = try PixelBuffer(width: width, height: height, channels: 3, pixels: pixels)
    let bytes = ImageEncoder.encodePPM(buffer)
    return try ImageData.load(bytes)
}

/// Same synthetic noise buffer as `makeNoiseImage`, but tagged as `.jpeg`
/// instead of round-tripping through PPM. `DoubleCompressionAnalyzer` only
/// does its real (DCT/histogram) work on JPEG-tagged input -- everything
/// else is a cheap "not applicable" early return -- so benchmarking it
/// against a PPM-tagged image the way the other analyzers are benchmarked
/// would measure that early return instead of the actual cost.
func makeNoiseJPEGImage(width: Int, height: Int) throws -> ImageData {
    var generator = SeededGenerator(seed: UInt64(width * 31 + height))
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    for i in 0..<pixels.count {
        pixels[i] = generator.nextByte()
    }
    let buffer = try PixelBuffer(width: width, height: height, channels: 3, pixels: pixels)
    return ImageData(rawBytes: [0xFF, 0xD8, 0xFF, 0xD9], pixels: buffer, format: .jpeg)
}

func timeMilliseconds(_ body: () throws -> Void) rethrows -> Double {
    let start = Date()
    try body()
    return Date().timeIntervalSince(start) * 1000
}

/// Parses `--json <path>` out of argv. Everything else this executable
/// takes is fixed (sizes, analyzers), so this is the only flag worth a
/// real parser for.
func jsonOutputPath(_ arguments: [String]) -> String? {
    guard let flagIndex = arguments.firstIndex(of: "--json"), arguments.index(after: flagIndex) < arguments.count else {
        return nil
    }
    return arguments[arguments.index(after: flagIndex)]
}

let sizes = [(64, 64), (128, 128), (256, 256)]
let config = ForensicLensConfig.default
let ela = ELAAnalyzer()
let metadata = MetadataAnalyzer()
let clone = CloneDetectionAnalyzer()
let doubleCompression = DoubleCompressionAnalyzer()
let prnu = PRNUAnalyzer()
let cfa = CFAAnalyzer()
let jpegGhost = JPEGGhostAnalyzer()
let noiseLevel = NoiseLevelAnalyzer()
var jsonResults: [BenchmarkResult] = []

/// Column alignment is done by hand with plain String concatenation
/// instead of `String(format:)`'s `%@` specifier, since that depends on
/// Objective-C bridging that swift-corelibs-foundation doesn't reliably
/// support on Linux.
func padded(_ text: String, to width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

print("ForensicLens benchmark")
print("=======================")
print(padded("size", to: 12) + padded("pixels", to: 10) + padded("ela (ms)", to: 14) + padded("clone (ms)", to: 14) + padded("doublecomp (ms)", to: 18) + padded("prnu (ms)", to: 14) + padded("cfa (ms)", to: 14) + padded("jpegghost (ms)", to: 16) + padded("noiselevel (ms)", to: 17) + "metadata (ms)")

for (width, height) in sizes {
    let image = try makeNoiseImage(width: width, height: height)
    let jpegImage = try makeNoiseJPEGImage(width: width, height: height)

    let elaTime = try timeMilliseconds { _ = try ela.analyze(image, config: config) }
    let cloneTime = try timeMilliseconds { _ = try clone.analyze(image, config: config) }
    let doubleCompressionTime = try timeMilliseconds { _ = try doubleCompression.analyze(jpegImage, config: config) }
    // At the default 64px block size, the 64x64 image holds a single block,
    // below the four PRNU needs, so that row only measures the size check.
    // The larger sizes run the full wavelet denoise and consistency pass.
    let prnuTime = try timeMilliseconds { _ = try prnu.analyze(image, config: config) }
    // Random noise has no demosaicing trace, so CFA analysis measures every
    // block and then stops at the image-level "no trace" check, skipping
    // only the cheap per-block scoring.
    let cfaTime = try timeMilliseconds { _ = try cfa.analyze(image, config: config) }
    // Never-compressed noise has no JPEG history, but finding that out takes
    // the full quality sweep, so this times the whole cost.
    let jpegGhostTime = try timeMilliseconds { _ = try jpegGhost.analyze(image, config: config) }
    // Random noise is the same noise level everywhere, so every block is
    // measured and compared: this times the whole cost, which is the point
    // of having it next to PRNU and CFA.
    let noiseLevelTime = try timeMilliseconds { _ = try noiseLevel.analyze(image, config: config) }
    // MetadataAnalyzer only reads file headers, so it's timed against the
    // same buffer even though this synthetic PPM carries no EXIF -- the
    // point is to show its cost is essentially zero next to pixel analysis.
    let metadataTime = try timeMilliseconds { _ = try metadata.analyze(image, config: config) }

    let row = padded("\(width)x\(height)", to: 12)
        + padded("\(width * height)", to: 10)
        + padded(String(format: "%.2f", elaTime), to: 14)
        + padded(String(format: "%.2f", cloneTime), to: 14)
        + padded(String(format: "%.2f", doubleCompressionTime), to: 18)
        + padded(String(format: "%.2f", prnuTime), to: 14)
        + padded(String(format: "%.2f", cfaTime), to: 14)
        + padded(String(format: "%.2f", jpegGhostTime), to: 16)
        + padded(String(format: "%.2f", noiseLevelTime), to: 17)
        + String(format: "%.4f", metadataTime)
    print(row)

    let sizeLabel = "\(width)x\(height)"
    jsonResults.append(BenchmarkResult(analyzer: "ELA", size: sizeLabel, pixels: width * height, milliseconds: elaTime))
    jsonResults.append(BenchmarkResult(analyzer: "Clone Detection", size: sizeLabel, pixels: width * height, milliseconds: cloneTime))
    jsonResults.append(BenchmarkResult(analyzer: "Double Compression", size: sizeLabel, pixels: width * height, milliseconds: doubleCompressionTime))
    jsonResults.append(BenchmarkResult(analyzer: "PRNU", size: sizeLabel, pixels: width * height, milliseconds: prnuTime))
    jsonResults.append(BenchmarkResult(analyzer: "CFA", size: sizeLabel, pixels: width * height, milliseconds: cfaTime))
    jsonResults.append(BenchmarkResult(analyzer: "JPEG Ghost", size: sizeLabel, pixels: width * height, milliseconds: jpegGhostTime))
    jsonResults.append(BenchmarkResult(analyzer: "Noise Level", size: sizeLabel, pixels: width * height, milliseconds: noiseLevelTime))
    jsonResults.append(BenchmarkResult(analyzer: "Metadata", size: sizeLabel, pixels: width * height, milliseconds: metadataTime))
}

if let jsonPath = jsonOutputPath(CommandLine.arguments) {
    let isoFormatter = ISO8601DateFormatter()
    let report = BenchmarkReport(generatedAt: isoFormatter.string(from: Date()), results: jsonResults)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(report)
    try data.write(to: URL(fileURLWithPath: jsonPath))
    print("\nWrote JSON results to \(jsonPath)")
}
