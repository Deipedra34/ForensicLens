/// The calibration profiles and plain-language wording confidence
/// calibration and the narrative know about.
///
/// `builtIn` covers the image analyzers. A module that adds checks of its
/// own -- video analysis adds encoding-structure and cross-frame checks --
/// extends it with `adding(profiles:wordings:)` and hands the result to
/// `ConfidenceCalibrator`, `NarrativeGenerator`, or `ReportExplainer`,
/// instead of this module having to know about those checks.
public struct DetectorCatalog: Sendable {
    public let profiles: [DetectorProfile]
    public let wordings: [DetectorWording]

    public init(profiles: [DetectorProfile], wordings: [DetectorWording]) {
        self.profiles = profiles
        self.wordings = wordings
    }

    /// The built-in image analyzers.
    public static let builtIn = DetectorCatalog(profiles: DetectorProfile.builtIn, wordings: DetectorWording.builtIn)

    /// This catalog plus `profiles` and `wordings`. An entry for an analyzer
    /// ID already in the catalog replaces it.
    public func adding(profiles extraProfiles: [DetectorProfile], wordings extraWordings: [DetectorWording]) -> DetectorCatalog {
        let profileIDs = Set(extraProfiles.map(\.analyzerID))
        let wordingIDs = Set(extraWordings.map(\.analyzerID))
        return DetectorCatalog(
            profiles: profiles.filter { !profileIDs.contains($0.analyzerID) } + extraProfiles,
            wordings: wordings.filter { !wordingIDs.contains($0.analyzerID) } + extraWordings
        )
    }

    /// The profile for `analyzerID`, or a neutral one (see
    /// `DetectorProfile.profile(for:)`) for an analyzer this catalog doesn't know.
    public func profile(for analyzerID: String) -> DetectorProfile {
        profiles.first { $0.analyzerID == analyzerID } ?? DetectorProfile.neutral(for: analyzerID)
    }

    /// The wording for `analyzerID`, or generic wording for an analyzer this
    /// catalog doesn't know.
    public func wording(for analyzerID: String) -> DetectorWording {
        wordings.first { $0.analyzerID == analyzerID } ?? DetectorWording.generic(for: analyzerID)
    }
}
