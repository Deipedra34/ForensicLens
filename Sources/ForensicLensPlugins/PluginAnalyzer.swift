import Foundation
import ForensicLens
import ImageDecoding
import ForensicLensPluginAPI

/// Calls loaded detectors and turns their answers into findings.
///
/// Whatever a plugin returns is checked before it reaches a report: the
/// identifier is forced to the detector that was asked, scores and weights
/// are kept in range, and the number and length of its sentences and
/// regions are capped, so a misbehaving plugin can't flood or corrupt a
/// report. A plugin that timed out or crashed earlier in the run isn't
/// called again (`PluginHealth`); every one of its later findings says why.
public struct PluginCaller: Sendable {
    public let set: PluginSet

    public init(set: PluginSet) {
        self.set = set
    }

    static let maximumIndicators = 200
    static let maximumPlaces = 500
    static let maximumText = 1000

    public func finding(_ detector: LoadedDetector, input: PluginInput) -> AnalyzerFinding {
        if let reason = set.health.reason(for: detector.plugin.identifier) {
            return failed(detector, "\(reason), so it's skipped for the rest of this run")
        }
        let request: [UInt8]
        do {
            request = try PluginWire.encodeRequest(detector: detector.identifier, input: input)
        } catch {
            return failed(detector, "\(error)")
        }
        switch detector.runner.call(request, timeout: set.timeout) {
        case .response(.finding(let finding)):
            return Self.sanitized(finding, as: detector.identifier)
        case .response(.failure(let message)):
            return failed(detector, message)
        case .timedOut(let seconds):
            let reason = "\(detector.plugin.name) didn't finish within \(Int(seconds)) s"
            set.health.disable(detector.plugin.identifier, reason: reason)
            return failed(detector, reason)
        case .crashed(let reason):
            set.health.disable(detector.plugin.identifier, reason: "\(detector.plugin.name) crashed earlier in this run")
            return failed(detector, reason)
        case .failed(let reason):
            return failed(detector, reason)
        }
    }

    /// The engine's wording for an analyzer that couldn't run, which reads
    /// as "failed": neither evidence for nor against the input.
    func failed(_ detector: LoadedDetector, _ reason: String) -> AnalyzerFinding {
        AnalyzerFinding(analyzerID: detector.identifier, score: 0,
                        summary: "Could not run \(detector.wording.name) (plugin \(detector.plugin.name)): \(String(reason.prefix(Self.maximumText)))",
                        indicators: [])
    }

    /// `finding` with its identifier forced to `identifier` and everything in it bounded.
    static func sanitized(_ finding: PluginFinding, as identifier: String) -> AnalyzerFinding {
        var indicators: [Indicator] = []
        for indicator in finding.indicators.prefix(maximumIndicators) {
            var regions: [Region] = []
            for region in indicator.regions.prefix(maximumPlaces) {
                regions.append(Region(x: region.x, y: region.y, width: max(0, region.width), height: max(0, region.height)))
            }
            var timeRanges: [TimeRange] = []
            for range in indicator.timeRanges.prefix(maximumPlaces) {
                timeRanges.append(TimeRange(start: range.start, end: range.end, firstFrame: range.firstFrame, lastFrame: range.lastFrame))
            }
            let weight = indicator.weight.isFinite ? min(100, max(0, indicator.weight)) : 0
            indicators.append(Indicator(message: String(indicator.message.prefix(maximumText)), weight: weight, regions: regions, timeRanges: timeRanges))
        }
        return AnalyzerFinding(analyzerID: identifier, score: finding.score, summary: String(finding.summary.prefix(maximumText)), indicators: indicators)
    }
}

/// A plugin detector as an image analyzer, run on each image -- or each
/// sampled video frame -- alongside the built-in checks, and always on the
/// whole image rather than tile by tile.
public struct PluginAnalyzer: WholeImageAnalyzer {
    public let detector: LoadedDetector
    let caller: PluginCaller
    /// `.image` for still images, `.video` for frames sampled from a video.
    let kind: PluginInputKind

    public var identifier: String { detector.identifier }
    public var displayName: String { detector.wording.name }

    public func analyze(_ image: ImageData, config: ForensicLensConfig) throws -> AnalyzerFinding {
        guard let pixels = image.pixels else {
            // Say why, when the file's pixels couldn't be decoded (an unsupported JPEG variant, say).
            let reason = image.pixelDecodingFailure.map { " " + $0 } ?? ""
            return .clean(analyzerID: identifier, summary: "\(detector.wording.name) needs decoded pixels, which this file doesn't have; not applicable.\(reason)")
        }
        var metadata: [String: String] = [:]
        if let format = image.format {
            metadata["format"] = format.displayName
        }
        let input = PluginInput(kind: kind, pixels: PluginPixels(width: pixels.width, height: pixels.height, channels: pixels.channels, bytes: pixels.pixels),
                                metadata: metadata)
        return caller.finding(detector, input: input)
    }
}

extension PluginSet {
    public var caller: PluginCaller {
        PluginCaller(set: self)
    }

    /// The enabled image detectors, as analyzers for `ForensicLensEngine`.
    public func imageAnalyzers() -> [any Analyzer] {
        let caller = self.caller
        return detectors(for: .image).map { PluginAnalyzer(detector: $0, caller: caller, kind: .image) }
    }

    /// The enabled video detectors, as analyzers for each sampled frame.
    public func frameAnalyzers() -> [any Analyzer] {
        let caller = self.caller
        return detectors(for: .video).map { PluginAnalyzer(detector: $0, caller: caller, kind: .video) }
    }
}
