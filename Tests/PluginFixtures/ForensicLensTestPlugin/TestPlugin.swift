import Foundation
import ForensicLensPluginAPI

// A plugin for ForensicLens's own tests: detectors that behave well, and
// detectors that misbehave on purpose, so the host's timeout and crash
// isolation can be tested against a real loaded library.

/// Flags the top-left 4x4 corner of an image, or the first half second of
/// audio: a predictable finding to look for in reports.
struct WellBehaved: ForensicDetector {
    let identifier = "test.ok"
    let inputKinds: Set<PluginInputKind> = [.image, .video, .audio]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        if input.kind == .audio {
            return PluginFinding(analyzerID: identifier, score: 55, summary: "Test finding in the audio.",
                                 indicators: [PluginIndicator(message: "The first half second.", weight: 55, timeRanges: [PluginTimeRange(start: 0, end: 0.5)])])
        }
        return PluginFinding(analyzerID: identifier, score: 55, summary: "Test finding in the corner.",
                             indicators: [PluginIndicator(message: "The top-left corner.", weight: 55, regions: [PluginRegion(x: 0, y: 0, width: 4, height: 4)])])
    }
}

/// Never finishes in time.
struct Slow: ForensicDetector {
    let identifier = "test.slow"
    let inputKinds: Set<PluginInputKind> = [.image]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        Thread.sleep(forTimeInterval: 60)
        return .clean(identifier, summary: "Finally done.")
    }
}

/// Crashes the process it runs in.
struct Crashing: ForensicDetector {
    let identifier = "test.crash"
    let inputKinds: Set<PluginInputKind> = [.image]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        let values: [Int] = []
        // An out-of-bounds read: a trap, as a real bug would cause.
        let index = input.metadata["index"].flatMap(Int.init) ?? 1
        return .clean(identifier, summary: "\(values[index])")
    }
}

/// Throws instead of returning a finding.
struct Throwing: ForensicDetector {
    struct Failure: Error, CustomStringConvertible {
        var description: String { "deliberate failure" }
    }

    let identifier = "test.throws"
    let inputKinds: Set<PluginInputKind> = [.image]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        throw Failure()
    }
}

/// Never applies.
struct NeverApplies: ForensicDetector {
    let identifier = "test.notapplicable"
    let inputKinds: Set<PluginInputKind> = [.image]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        .notApplicable(identifier, reason: "Test inputs are out of scope")
    }
}

@_cdecl("forensiclens_plugin_v1")
public func forensiclensPluginV1() -> UnsafeRawPointer {
    PluginExport.register([WellBehaved(), Slow(), Crashing(), Throwing(), NeverApplies()])
}
