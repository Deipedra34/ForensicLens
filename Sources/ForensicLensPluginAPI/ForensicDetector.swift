/// A detector a plugin provides: the one protocol a plugin author implements.
///
/// ```swift
/// struct FlatRegionsDetector: ForensicDetector {
///     let identifier = "example.flatregions"
///     let inputKinds: Set<PluginInputKind> = [.image, .video]
///
///     func analyze(_ input: PluginInput) throws -> PluginFinding {
///         guard let pixels = input.pixels else {
///             return .notApplicable(identifier, reason: "No decoded pixels")
///         }
///         ...
///         return PluginFinding(analyzerID: identifier, score: 60, summary: "...", indicators: [...])
///     }
/// }
/// ```
///
/// ForensicLens calls `analyze` once per input -- each image, each sampled
/// video frame, each audio track -- of a kind in `inputKinds`, and puts the
/// result next to the built-in detectors' findings. It may call it from any
/// thread, possibly in a separate process, and gives up on it after the
/// configured timeout, so keep it free of shared mutable state.
///
/// The detector's name and the sentences the narrative uses for it come
/// from the plugin's manifest, not from code, so they can be read and
/// checked before any of the plugin's code runs.
public protocol ForensicDetector: Sendable {
    /// A stable identifier, unique across all detectors: lowercase letters,
    /// digits, `.`, `-`, and `_`, namespaced by the plugin ("example.flatregions").
    /// It must match the manifest, and is what users enable, disable, and
    /// run it by.
    var identifier: String { get }

    /// The inputs it examines. It's only called for these.
    var inputKinds: Set<PluginInputKind> { get }

    /// Examines `input`. Throwing reports the detector as having failed on
    /// this input (with the error as the reason); it doesn't stop the
    /// analysis.
    func analyze(_ input: PluginInput) throws -> PluginFinding
}
