import Foundation

/// Errors surfaced while reading or parsing `forensiclens.yaml`.
public enum ConfigError: Error, Equatable, CustomStringConvertible {
    /// A line couldn't be parsed as either a section header or a `key: value` pair.
    case malformedLine(number: Int, text: String)

    /// A key was recognized but its value couldn't be converted to the
    /// expected type (e.g. `qualityLevel: banana`).
    case invalidValue(key: String, value: String)

    /// A key appeared under a section that doesn't have a slot for it.
    case unknownKey(section: String, key: String)

    public var description: String {
        switch self {
        case .malformedLine(let number, let text):
            return "Could not parse line \(number): \"\(text)\""
        case .invalidValue(let key, let value):
            return "Invalid value for \"\(key)\": \"\(value)\""
        case .unknownKey(let section, let key):
            return "Unknown config key \"\(key)\" under section \"\(section)\""
        }
    }
}

/// Loads `ForensicLensConfig` from a YAML file.
///
/// This is not a general-purpose YAML implementation. Pulling in a full
/// YAML parser (or an external dependency) for a config file with three
/// flat sections would be a lot of machinery for very little payoff, and
/// it'd work against the whole "no dependencies, builds offline" point of
/// this project. So instead it reads the small subset of YAML the shipped
/// `forensiclens.yaml` actually uses: two-space-indented `key: value`
/// pairs grouped under top-level section headers, scalar values (bools,
/// numbers, strings), and inline `[a, b, c]` lists. Comments (`#`) and
/// blank lines are ignored. Anything outside that subset gets reported as
/// a typed `ConfigError` rather than silently ignored or guessed at.
public enum ConfigLoader {
    /// Parses `yaml`, applying its values on top of `ForensicLensConfig.default`
    /// so a config file only needs to mention the keys it wants to override.
    public static func parse(_ yaml: String) throws -> ForensicLensConfig {
        var config = ForensicLensConfig.default
        var currentSection: String?

        for (index, rawLine) in yaml.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let lineNumber = index + 1
            let withoutComment = stripComment(String(rawLine))
            guard !withoutComment.trimmingWhitespace().isEmpty else { continue }

            let indent = withoutComment.prefix(while: { $0 == " " }).count

            if indent == 0 {
                // Section header: "ela:", "metadata:", "cloneDetection:"
                let trimmed = withoutComment.trimmingWhitespace()
                guard trimmed.hasSuffix(":") else {
                    throw ConfigError.malformedLine(number: lineNumber, text: rawLine.description)
                }
                currentSection = String(trimmed.dropLast())
                continue
            }

            guard let section = currentSection else {
                throw ConfigError.malformedLine(number: lineNumber, text: rawLine.description)
            }
            guard let (key, value) = splitKeyValue(withoutComment.trimmingWhitespace()) else {
                throw ConfigError.malformedLine(number: lineNumber, text: rawLine.description)
            }

            try apply(section: section, key: key, value: value, to: &config)
        }

        return config
    }

    /// Loads and parses a config file from disk. If no file exists at
    /// `path`, returns `ForensicLensConfig.default` rather than throwing --
    /// a missing config file is a normal, expected way to run ForensicLens
    /// with defaults, not an error.
    public static func load(contentsOfFile path: String) throws -> ForensicLensConfig {
        guard FileManager.default.fileExists(atPath: path) else {
            return ForensicLensConfig.default
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        return try parse(text)
    }

    private static func stripComment(_ line: String) -> String {
        guard let hashIndex = line.firstIndex(of: "#") else { return line }
        // A '#' inside a quoted string would need smarter handling; the
        // shipped config never quotes a value containing '#', so a simple
        // cut is sufficient here.
        return String(line[line.startIndex..<hashIndex])
    }

    private static func splitKeyValue(_ line: String) -> (key: String, value: String)? {
        guard let colonIndex = line.firstIndex(of: ":") else { return nil }
        let key = line[line.startIndex..<colonIndex].trimmingWhitespace()
        let value = line[line.index(after: colonIndex)...].trimmingWhitespace()
        guard !key.isEmpty else { return nil }
        return (key, value)
    }

    /// Sections owned by optional modules rather than by image analysis.
    /// Their keys are kept as raw strings in `ForensicLensConfig.moduleSettings`
    /// for the owning module to validate: `video` and `audio` belong to
    /// VideoForensics, `plugins` to ForensicLensPlugins.
    public static let moduleSections: Set<String> = ["video", "audio", "plugins"]

    private static func apply(section: String, key: String, value: String, to config: inout ForensicLensConfig) throws {
        if moduleSections.contains(section) {
            config.moduleSettings[section, default: [:]][key] = value
            return
        }
        switch section {
        case "ela":
            try applyELA(key: key, value: value, to: &config.ela)
        case "metadata":
            try applyMetadata(key: key, value: value, to: &config.metadata)
        case "cloneDetection":
            try applyCloneDetection(key: key, value: value, to: &config.cloneDetection)
        case "doubleCompression":
            try applyDoubleCompression(key: key, value: value, to: &config.doubleCompression)
        case "tiling":
            try applyTiling(key: key, value: value, to: &config.tiling)
        case "prnu":
            try applyPRNU(key: key, value: value, to: &config.prnu)
        case "cfa":
            try applyCFA(key: key, value: value, to: &config.cfa)
        case "jpegGhost":
            try applyJPEGGhost(key: key, value: value, to: &config.jpegGhost)
        case "thumbnail":
            try applyThumbnail(key: key, value: value, to: &config.thumbnail)
        case "aiGenerated":
            try applyAIGenerated(key: key, value: value, to: &config.aiGenerated)
        case "noiseLevel":
            try applyNoiseLevel(key: key, value: value, to: &config.noiseLevel)
        case "report":
            try applyReport(key: key, value: value, to: &config.report)
        case "decoding":
            try applyDecoding(key: key, value: value, to: &config.decoding)
        default:
            throw ConfigError.unknownKey(section: section, key: key)
        }
    }

    private static func applyELA(key: String, value: String, to ela: inout ForensicLensConfig.ELAConfig) throws {
        switch key {
        case "enabled":
            ela.enabled = try parseBool(key: key, value: value)
        case "elaQualityLevels":
            ela.elaQualityLevels = try parseIntList(key: key, value: value)
        case "qualityLevel":
            // Backward-compatible alias for the old single-quality config
            // shape (pre-multi-quality ELA). A bare scalar here becomes a
            // one-element `elaQualityLevels` list rather than failing to
            // parse.
            ela.elaQualityLevels = [try parseInt(key: key, value: value)]
        case "errorThreshold":
            ela.errorThreshold = try parseDouble(key: key, value: value)
        case "flaggedRegionFraction":
            ela.flaggedRegionFraction = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "ela", key: key)
        }
    }

    private static func applyMetadata(key: String, value: String, to metadata: inout ForensicLensConfig.MetadataConfig) throws {
        switch key {
        case "enabled":
            metadata.enabled = try parseBool(key: key, value: value)
        case "flagMissingExif":
            metadata.flagMissingExif = try parseBool(key: key, value: value)
        case "suspiciousSoftwareKeywords":
            metadata.suspiciousSoftwareKeywords = try parseStringList(key: key, value: value)
        case "maxTimestampDriftSeconds":
            metadata.maxTimestampDriftSeconds = try parseInt(key: key, value: value)
        case "maxGPSTimestampDriftSeconds":
            metadata.maxGPSTimestampDriftSeconds = try parseInt(key: key, value: value)
        case "maxDigitizedDriftSeconds":
            metadata.maxDigitizedDriftSeconds = try parseInt(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "metadata", key: key)
        }
    }

    private static func applyCloneDetection(key: String, value: String, to clone: inout ForensicLensConfig.CloneDetectionConfig) throws {
        switch key {
        case "enabled":
            clone.enabled = try parseBool(key: key, value: value)
        case "blockSize":
            clone.blockSize = try parseInt(key: key, value: value)
        case "blockStride":
            clone.blockStride = try parseInt(key: key, value: value)
        case "minimumBlockVariance":
            clone.minimumBlockVariance = try parseDouble(key: key, value: value)
        case "similarityThreshold":
            clone.similarityThreshold = try parseDouble(key: key, value: value)
        case "minimumBlockDistance":
            clone.minimumBlockDistance = try parseInt(key: key, value: value)
        case "featureMatchingEnabled":
            clone.featureMatchingEnabled = try parseBool(key: key, value: value)
        case "minimumMatchedKeypoints":
            clone.minimumMatchedKeypoints = try parseInt(key: key, value: value)
        case "ransacReprojectionThreshold":
            clone.ransacReprojectionThreshold = try parseDouble(key: key, value: value)
        case "maximumKeypoints":
            clone.maximumKeypoints = try parseInt(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "cloneDetection", key: key)
        }
    }

    private static func applyDoubleCompression(key: String, value: String, to doubleCompression: inout ForensicLensConfig.DoubleCompressionConfig) throws {
        switch key {
        case "enabled":
            doubleCompression.enabled = try parseBool(key: key, value: value)
        case "acCoefficientRow":
            doubleCompression.acCoefficientRow = try parseInt(key: key, value: value)
        case "acCoefficientColumn":
            doubleCompression.acCoefficientColumn = try parseInt(key: key, value: value)
        case "periodicityThreshold":
            doubleCompression.periodicityThreshold = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "doubleCompression", key: key)
        }
    }

    private static func applyTiling(key: String, value: String, to tiling: inout ForensicLensConfig.TilingConfig) throws {
        switch key {
        case "enabled":
            tiling.enabled = try parseBool(key: key, value: value)
        case "tilingThreshold":
            tiling.tilingThreshold = try parseInt(key: key, value: value)
        case "tileSize":
            tiling.tileSize = try parseInt(key: key, value: value)
        case "tileOverlap":
            tiling.tileOverlap = try parseInt(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "tiling", key: key)
        }
    }

    private static func applyPRNU(key: String, value: String, to prnu: inout ForensicLensConfig.PRNUConfig) throws {
        switch key {
        case "enabled":
            prnu.enabled = try parseBool(key: key, value: value)
        case "blockSize":
            prnu.blockSize = try parseInt(key: key, value: value)
        case "correlationThreshold":
            prnu.correlationThreshold = try parseDouble(key: key, value: value)
        case "maximumWorkingDimension":
            prnu.maximumWorkingDimension = try parseInt(key: key, value: value)
        case "referenceFolder":
            prnu.referenceFolder = parseOptionalPath(value)
        default:
            throw ConfigError.unknownKey(section: "prnu", key: key)
        }
    }

    private static func applyCFA(key: String, value: String, to cfa: inout ForensicLensConfig.CFAConfig) throws {
        switch key {
        case "enabled":
            cfa.enabled = try parseBool(key: key, value: value)
        case "blockSize":
            cfa.blockSize = try parseInt(key: key, value: value)
        case "consistencyThreshold":
            cfa.consistencyThreshold = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "cfa", key: key)
        }
    }

    private static func applyJPEGGhost(key: String, value: String, to ghost: inout ForensicLensConfig.JPEGGhostConfig) throws {
        switch key {
        case "enabled":
            ghost.enabled = try parseBool(key: key, value: value)
        case "minimumQuality":
            ghost.minimumQuality = try parseInt(key: key, value: value)
        case "maximumQuality":
            ghost.maximumQuality = try parseInt(key: key, value: value)
        case "qualityStep":
            ghost.qualityStep = try parseInt(key: key, value: value)
        case "blockSize":
            ghost.blockSize = try parseInt(key: key, value: value)
        case "disagreementThreshold":
            ghost.disagreementThreshold = try parseInt(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "jpegGhost", key: key)
        }
    }

    private static func applyThumbnail(key: String, value: String, to thumbnail: inout ForensicLensConfig.ThumbnailConfig) throws {
        switch key {
        case "enabled":
            thumbnail.enabled = try parseBool(key: key, value: value)
        case "similarityThreshold":
            thumbnail.similarityThreshold = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "thumbnail", key: key)
        }
    }

    private static func applyNoiseLevel(key: String, value: String, to noiseLevel: inout ForensicLensConfig.NoiseLevelConfig) throws {
        switch key {
        case "enabled":
            noiseLevel.enabled = try parseBool(key: key, value: value)
        case "blockSize":
            noiseLevel.blockSize = try parseInt(key: key, value: value)
        case "smoothThreshold":
            noiseLevel.smoothThreshold = try parseDouble(key: key, value: value)
        case "noisyThreshold":
            noiseLevel.noisyThreshold = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "noiseLevel", key: key)
        }
    }

    private static func applyDecoding(key: String, value: String, to decoding: inout ForensicLensConfig.DecodingConfig) throws {
        switch key {
        case "jpegPixels":
            decoding.jpegPixels = try parseBool(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "decoding", key: key)
        }
    }

    private static func applyReport(key: String, value: String, to report: inout ForensicLensConfig.ReportConfig) throws {
        switch key {
        case "narrative":
            report.narrative = try parseBool(key: key, value: value)
        case "narrativeVerbosity":
            guard let verbosity = NarrativeVerbosity(rawValue: value.lowercased()) else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            report.narrativeVerbosity = verbosity
        default:
            throw ConfigError.unknownKey(section: "report", key: key)
        }
    }

    private static func applyAIGenerated(key: String, value: String, to aiGenerated: inout ForensicLensConfig.AIGeneratedConfig) throws {
        switch key {
        case "enabled":
            aiGenerated.enabled = try parseBool(key: key, value: value)
        case "spectralSensitivity":
            aiGenerated.spectralSensitivity = try parseDouble(key: key, value: value)
        case "prnuAbsenceThreshold":
            aiGenerated.prnuAbsenceThreshold = try parseDouble(key: key, value: value)
        case "singleSignalWeight":
            aiGenerated.singleSignalWeight = try parseDouble(key: key, value: value)
        default:
            throw ConfigError.unknownKey(section: "aiGenerated", key: key)
        }
    }

    /// A path value, with surrounding double quotes removed. An empty
    /// value, `null`, or `~` (YAML's spellings of "nothing") means no path.
    private static func parseOptionalPath(_ value: String) -> String? {
        var path = value.trimmingWhitespace()
        if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") {
            path.removeFirst()
            path.removeLast()
        }
        guard !path.isEmpty, path != "null", path != "~" else { return nil }
        return path
    }

    private static func parseBool(key: String, value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "yes": return true
        case "false", "no": return false
        default: throw ConfigError.invalidValue(key: key, value: value)
        }
    }

    private static func parseInt(key: String, value: String) throws -> Int {
        guard let parsed = Int(value) else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        return parsed
    }

    private static func parseDouble(key: String, value: String) throws -> Double {
        guard let parsed = Double(value) else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        return parsed
    }

    /// Parses either an inline `[a, b, c]` list of integers, or a single
    /// bare integer, into an `[Int]`. The bare-scalar form exists so
    /// `elaQualityLevels: 75` -- e.g. a config hand-edited by someone still
    /// thinking in the old single-quality shape -- parses as `[75]`
    /// instead of throwing.
    private static func parseIntList(key: String, value: String) throws -> [Int] {
        let trimmed = value.trimmingWhitespace()
        guard trimmed.hasPrefix("[") else {
            return [try parseInt(key: key, value: trimmed)]
        }
        guard trimmed.hasSuffix("]") else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        var inner = trimmed
        inner.removeFirst()
        inner.removeLast()
        guard !inner.trimmingWhitespace().isEmpty else { return [] }
        return try inner.split(separator: ",").map { entry in
            guard let parsed = Int(entry.trimmingWhitespace()) else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            return parsed
        }
    }

    private static func parseStringList(key: String, value: String) throws -> [String] {
        var trimmed = value.trimmingWhitespace()
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        trimmed.removeFirst()
        trimmed.removeLast()
        guard !trimmed.trimmingWhitespace().isEmpty else { return [] }
        return trimmed.split(separator: ",").map { entry in
            var item = entry.trimmingWhitespace()
            if item.hasPrefix("\""), item.hasSuffix("\""), item.count >= 2 {
                item.removeFirst()
                item.removeLast()
            }
            return item
        }
    }
}

extension String {
    /// Trims leading and trailing ASCII whitespace.
    func trimmingWhitespace() -> String {
        var start = startIndex
        var end = endIndex
        while start < end, self[start] == " " || self[start] == "\t" || self[start] == "\r" {
            start = index(after: start)
        }
        while end > start {
            let before = index(before: end)
            if self[before] == " " || self[before] == "\t" || self[before] == "\r" {
                end = before
            } else {
                break
            }
        }
        return String(self[start..<end])
    }
}

extension Substring {
    func trimmingWhitespace() -> String {
        String(self).trimmingWhitespace()
    }
}
