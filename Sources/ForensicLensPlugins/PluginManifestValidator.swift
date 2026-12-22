import Foundation
import ForensicLens
import ForensicLensPluginAPI

/// Why a manifest was rejected.
public enum PluginManifestError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case malformed(String)
    case unsupportedManifestVersion(Int)
    case incompatibleAPIVersion(required: Int, supported: ClosedRange<Int>)
    case invalidField(field: String, reason: String)
    case reservedIdentifier(String)
    case duplicateDetector(String)

    public var description: String {
        switch self {
        case .unreadable(let reason):
            return "the manifest can't be read: \(reason)"
        case .malformed(let reason):
            return "the manifest isn't valid JSON for a plugin manifest: \(reason)"
        case .unsupportedManifestVersion(let version):
            return "manifestVersion \(version) isn't supported (this version of ForensicLens reads \(PluginManifest.currentManifestVersion))"
        case .incompatibleAPIVersion(let required, let supported):
            let range = supported.lowerBound == supported.upperBound ? "\(supported.lowerBound)" : "\(supported.lowerBound)-\(supported.upperBound)"
            return "it targets plugin API version \(required), but this version of ForensicLens supports \(range); the plugin needs an update (or ForensicLens does)"
        case .invalidField(let field, let reason):
            return "\(field) \(reason)"
        case .reservedIdentifier(let identifier):
            return "detector \"\(identifier)\" has the identifier of a built-in check"
        case .duplicateDetector(let identifier):
            return "detector \"\(identifier)\" is listed twice"
        }
    }
}

/// A manifest that passed validation, with its values typed and its
/// defaults filled in.
public struct ValidatedManifest: Equatable, Sendable {
    public struct Detector: Equatable, Sendable {
        public let identifier: String
        public let inputKinds: Set<PluginInputKind>
        /// How calibration weighs it.
        public let profile: DetectorProfile
        /// How the narrative describes it.
        public let wording: DetectorWording
    }

    public let manifest: PluginManifest
    public let detectors: [Detector]
}

/// Checks a manifest before anything of the plugin is loaded.
public enum PluginManifestValidator {
    /// Identifiers of the built-in checks, which no plugin detector may take.
    public static let reservedIdentifiers: Set<String> = Set(ForensicLensEngine.builtInAnalyzerIDs)
        // The video and audio checks (VideoForensics, AudioForensics).
        .union(["gop", "prnutemporal", "audiosplice", "audiocodec", "audionoise"])

    static let maximumDetectors = 32
    static let maximumTextLength = 500

    /// The manifest in `data`, validated.
    public static func parse(_ data: Data) throws -> ValidatedManifest {
        let manifest: PluginManifest
        do {
            manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        } catch let DecodingError.keyNotFound(key, _) {
            throw PluginManifestError.malformed("the required field \"\(key.stringValue)\" is missing")
        } catch let DecodingError.typeMismatch(_, context) {
            throw PluginManifestError.malformed("\(path(context)) has the wrong type")
        } catch let DecodingError.valueNotFound(_, context) {
            throw PluginManifestError.malformed("\(path(context)) is null")
        } catch let DecodingError.dataCorrupted(context) {
            // Not the decoder's own description: on macOS it embeds the whole
            // underlying NSError, which is noisy and differs from Linux's.
            throw PluginManifestError.malformed(context.codingPath.isEmpty ? "the file isn't JSON" : "\(path(context)) has an invalid value")
        } catch {
            throw PluginManifestError.malformed("\(error)")
        }
        return try validate(manifest)
    }

    /// Checks every field of `manifest`, in order: the manifest format, API
    /// compatibility, the plugin's own fields, then each detector.
    public static func validate(_ manifest: PluginManifest) throws -> ValidatedManifest {
        guard manifest.manifestVersion == PluginManifest.currentManifestVersion else {
            throw PluginManifestError.unsupportedManifestVersion(manifest.manifestVersion)
        }
        guard PluginAPIVersion.supported.contains(manifest.apiVersion) else {
            throw PluginManifestError.incompatibleAPIVersion(required: manifest.apiVersion, supported: PluginAPIVersion.supported)
        }
        try requireIdentifier(manifest.identifier, field: "identifier")
        try requireText(manifest.name, field: "name", limit: 100)
        try requireText(manifest.author, field: "author", limit: 200)
        try requireText(manifest.version, field: "version", limit: 40)
        guard !manifest.version.contains(where: \.isWhitespace) else {
            throw PluginManifestError.invalidField(field: "version", reason: "must not contain spaces")
        }
        try requireLibraryName(manifest.library)
        guard !manifest.detectors.isEmpty else {
            throw PluginManifestError.invalidField(field: "detectors", reason: "must list at least one detector")
        }
        guard manifest.detectors.count <= maximumDetectors else {
            throw PluginManifestError.invalidField(field: "detectors", reason: "lists more than \(maximumDetectors) detectors")
        }

        var seen = Set<String>()
        var detectors: [ValidatedManifest.Detector] = []
        for (index, detector) in manifest.detectors.enumerated() {
            detectors.append(try validate(detector, at: index))
            guard seen.insert(detector.id).inserted else {
                throw PluginManifestError.duplicateDetector(detector.id)
            }
        }
        return ValidatedManifest(manifest: manifest, detectors: detectors)
    }

    static func validate(_ detector: PluginManifest.Detector, at index: Int) throws -> ValidatedManifest.Detector {
        let field = "detectors[\(index)]"
        try requireIdentifier(detector.id, field: "\(field).id")
        guard detector.id.contains(".") else {
            throw PluginManifestError.invalidField(field: "\(field).id", reason: "must be namespaced with a dot, like \"yourplugin.\(detector.id)\"")
        }
        guard !reservedIdentifiers.contains(detector.id) else {
            throw PluginManifestError.reservedIdentifier(detector.id)
        }
        try requireText(detector.name, field: "\(field).name", limit: 100)
        try requireText(detector.looksFor, field: "\(field).looksFor", limit: maximumTextLength)
        try requireText(detector.flagMeaning, field: "\(field).flagMeaning", limit: maximumTextLength)
        try requireText(detector.caveat, field: "\(field).caveat", limit: maximumTextLength)

        guard !detector.inputs.isEmpty else {
            throw PluginManifestError.invalidField(field: "\(field).inputs", reason: "must list at least one of image, video, audio")
        }
        var kinds = Set<PluginInputKind>()
        for input in detector.inputs {
            guard let kind = PluginInputKind(rawValue: input) else {
                throw PluginManifestError.invalidField(field: "\(field).inputs", reason: "has \"\(input)\"; use image, video, or audio")
            }
            kinds.insert(kind)
        }

        let familyName = detector.family ?? EvidenceFamily.other.rawValue
        guard let family = EvidenceFamily(rawValue: familyName) else {
            let names = EvidenceFamily.allCases.map(\.rawValue).joined(separator: ", ")
            throw PluginManifestError.invalidField(field: "\(field).family", reason: "is \"\(familyName)\"; use one of \(names)")
        }
        let reliability = detector.reliability ?? 0.5
        guard reliability.isFinite, (0.05...1).contains(reliability) else {
            throw PluginManifestError.invalidField(field: "\(field).reliability", reason: "must be between 0.05 and 1")
        }
        let ceiling = detector.scoreCeiling ?? 100
        guard ceiling.isFinite, (1...100).contains(ceiling) else {
            throw PluginManifestError.invalidField(field: "\(field).scoreCeiling", reason: "must be between 1 and 100")
        }

        let profile = DetectorProfile(analyzerID: detector.id, family: family, scoreCeiling: ceiling, localizes: detector.localizes ?? false,
                                      reliability: reliability, reliabilityNote: "Declared by the plugin that provides it.")
        let wording = DetectorWording(analyzerID: detector.id, name: detector.name, looksFor: detector.looksFor,
                                      flagMeaning: detector.flagMeaning, caveat: detector.caveat)
        return ValidatedManifest.Detector(identifier: detector.id, inputKinds: kinds, profile: profile, wording: wording)
    }

    // MARK: - Field rules

    /// Lowercase letters, digits, `.`, `-`, `_`; starting with a letter or
    /// digit; at most 64 characters.
    static func requireIdentifier(_ value: String, field: String) throws {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard let first = value.first, first.isLetter || first.isNumber, value.count <= 64, value.allSatisfy({ allowed.contains($0) }) else {
            throw PluginManifestError.invalidField(field: field, reason: "must be 1-64 lowercase letters, digits, '.', '-', or '_', starting with a letter or digit")
        }
    }

    static func requireText(_ value: String, field: String, limit: Int) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PluginManifestError.invalidField(field: field, reason: "must not be empty")
        }
        guard value.count <= limit else {
            throw PluginManifestError.invalidField(field: field, reason: "is longer than \(limit) characters")
        }
    }

    /// A bare base name: no directories, so a manifest can only ever point
    /// at a library in its own directory.
    static func requireLibraryName(_ value: String) throws {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !value.isEmpty, value.count <= 128, value.allSatisfy({ allowed.contains($0) }), !value.contains(".."), value.first != "." else {
            throw PluginManifestError.invalidField(field: "library", reason: "must be a library base name in the manifest's directory, with no path")
        }
    }

    static func path(_ context: DecodingError.Context) -> String {
        let components = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
        return components.isEmpty ? "the manifest" : components.joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
    }
}
