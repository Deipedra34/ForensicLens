import Foundation
import ForensicLensPluginAPI

// An example ForensicLens plugin with two detectors:
//
// - example.flatregions (images and video frames): finds blocks with no
//   texture at all. A camera's sensor noise leaves some variation in every
//   block of a real photo, so a perfectly uniform patch that isn't blown out
//   or crushed to black is worth a look -- it's what a solid-color fill, a
//   clumsy retouch, or a pasted graphic leaves behind.
// - example.clipping (audio): finds stretches where the waveform is pinned
//   at full scale. Clipping isn't editing in itself, but a clipped stretch in
//   an otherwise clean recording can mark a section recorded or boosted
//   separately.
//
// Both are deliberately simple: the point is to show the plugin API --
// regions, time ranges, "not applicable" -- not to be a strong detector.
// See docs/writing-a-plugin.md for a walkthrough.

/// Finds untextured blocks in an image.
struct FlatRegions: ForensicDetector {
    let identifier = "example.flatregions"
    let inputKinds: Set<PluginInputKind> = [.image, .video]

    /// Block size in pixels.
    static let block = 16
    /// A block whose luma varies less than this (standard deviation, 0-255)
    /// counts as flat. Sensor noise alone keeps real photos well above it.
    static let flatDeviation = 0.6
    /// Blocks this close to black or white are clipped, and flat in any photo.
    static let clippedMargin = 3.0
    /// The most regions reported; the summary still counts them all.
    static let maximumRegions = 50

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        guard let pixels = input.pixels else {
            return .notApplicable(identifier, reason: "No decoded pixels were provided")
        }
        let block = Self.block
        let columns = pixels.width / block
        let rows = pixels.height / block
        guard columns >= 2, rows >= 2 else {
            return .notApplicable(identifier, reason: "The image is smaller than \(2 * block)x\(2 * block) pixels")
        }

        var flat: [(column: Int, row: Int)] = []
        var assessed = 0
        for row in 0..<rows {
            for column in 0..<columns {
                guard let deviation = Self.deviation(pixels, column: column, row: row) else { continue }
                assessed += 1
                if deviation < Self.flatDeviation {
                    flat.append((column, row))
                }
            }
        }
        guard assessed > 0 else {
            return .notAssessed(identifier, reason: "every block is clipped to black or white")
        }
        guard !flat.isEmpty else {
            return .clean(identifier, summary: "Every block has the texture sensor noise leaves; no flat regions.")
        }
        let fraction = Double(flat.count) / Double(assessed)
        if fraction > 0.9 {
            return .notAssessed(identifier, reason: "almost the whole image is uniform (a graphic or a screenshot?), so flat blocks don't stand out")
        }

        let regions = Self.mergedRows(flat).prefix(Self.maximumRegions).map {
            PluginRegion(x: $0.column * block, y: $0.row * block, width: $0.length * block, height: block)
        }
        // Never above the manifest's scoreCeiling (70): the score is divided
        // by it to put this detector on the built-in checks' scale.
        let score = min(70, 20 + 300 * fraction)
        let percent = String(format: "%.1f", 100 * fraction)
        return PluginFinding(
            analyzerID: identifier,
            score: score,
            summary: "\(flat.count) of \(assessed) blocks (\(percent)%) have no texture at all.",
            indicators: [PluginIndicator(message: "Untextured \(block)x\(block) blocks, which sensor noise should never leave behind.",
                                         weight: score, regions: Array(regions))]
        )
    }

    /// The luma standard deviation of one block, or `nil` if the block is clipped.
    static func deviation(_ pixels: PluginPixels, column: Int, row: Int) -> Double? {
        var sum = 0.0
        var squares = 0.0
        let count = Double(block * block)
        for y in (row * block)..<((row + 1) * block) {
            for x in (column * block)..<((column + 1) * block) {
                let value = pixels.luma(x: x, y: y)
                sum += value
                squares += value * value
            }
        }
        let mean = sum / count
        guard mean > clippedMargin, mean < 255 - clippedMargin else { return nil }
        return max(0, squares / count - mean * mean).squareRoot()
    }

    /// Horizontally adjacent flat blocks in a row, joined into runs.
    static func mergedRows(_ blocks: [(column: Int, row: Int)]) -> [(column: Int, row: Int, length: Int)] {
        var runs: [(column: Int, row: Int, length: Int)] = []
        for block in blocks {
            if let last = runs.last, last.row == block.row, last.column + last.length == block.column {
                runs[runs.count - 1].length += 1
            } else {
                runs.append((block.column, block.row, 1))
            }
        }
        return runs
    }
}

/// Finds clipped stretches in audio.
struct Clipping: ForensicDetector {
    let identifier = "example.clipping"
    let inputKinds: Set<PluginInputKind> = [.audio]

    /// A sample at or beyond this magnitude is at full scale.
    static let fullScale: Float = 0.999
    /// At least this many full-scale samples in a row make a clip; a single
    /// peak touching full scale doesn't.
    static let minimumRun = 3
    /// Clips closer together than this (seconds) are one stretch.
    static let joinGap = 0.05
    /// The most stretches reported.
    static let maximumStretches = 50

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        guard let audio = input.audio, audio.sampleRate > 0 else {
            return .notApplicable(identifier, reason: "No decoded audio was provided")
        }
        guard audio.duration >= 0.1 else {
            return .notApplicable(identifier, reason: "The track is shorter than a tenth of a second")
        }

        var stretches: [(start: Double, end: Double)] = []
        var clippedSamples = 0
        var runStart: Int?
        let rate = Double(audio.sampleRate)
        func close(_ start: Int, _ end: Int) {
            guard end - start >= Self.minimumRun else { return }
            clippedSamples += end - start
            let from = Double(start) / rate
            let to = Double(end) / rate
            if let last = stretches.last, from - last.end <= Self.joinGap {
                stretches[stretches.count - 1].end = to
            } else {
                stretches.append((from, to))
            }
        }
        for (index, sample) in audio.samples.enumerated() {
            if abs(sample) >= Self.fullScale {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                close(start, index)
                runStart = nil
            }
        }
        if let start = runStart {
            close(start, audio.samples.count)
        }

        guard !stretches.isEmpty else {
            return .clean(identifier, summary: "The waveform never stays at full scale; no clipping.")
        }
        let clippedSeconds = Double(clippedSamples) / rate
        let fraction = clippedSeconds / audio.duration
        if fraction > 0.5 {
            return .notAssessed(identifier, reason: "most of the track is clipped, so no stretch stands out")
        }
        // Never above the manifest's scoreCeiling (50).
        let score = min(50, 20 + 300 * fraction)
        let ranges = stretches.prefix(Self.maximumStretches).map { PluginTimeRange(start: $0.start, end: $0.end) }
        return PluginFinding(
            analyzerID: identifier,
            score: score,
            summary: "\(stretches.count) clipped stretch(es), \(String(format: "%.2f", clippedSeconds)) s in all.",
            indicators: [PluginIndicator(message: "The waveform is pinned at full scale here.", weight: score, timeRanges: Array(ranges))]
        )
    }
}

/// The entry point ForensicLens looks up after loading the library. It must
/// have exactly this name, and return `PluginExport.register(...)`.
@_cdecl("forensiclens_plugin_v1")
public func forensiclensPluginV1() -> UnsafeRawPointer {
    PluginExport.register([FlatRegions(), Clipping()])
}
