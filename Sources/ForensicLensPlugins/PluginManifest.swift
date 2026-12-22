import Foundation

/// A plugin's manifest: `forensiclens-plugin.json`, next to its library.
///
/// Everything ForensicLens needs to decide whether to load a plugin --
/// what it is, who wrote it, which API version it targets, which library
/// holds its code, and what detectors it provides with the words the
/// narrative uses for them -- is in this file. It's read and validated
/// (`PluginManifestValidator`) before any of the plugin's code is loaded,
/// so a malformed or incompatible plugin is rejected without running
/// anything.
///
/// ```json
/// {
///   "manifestVersion": 1,
///   "identifier": "com.example.flatregions",
///   "name": "Flat Regions",
///   "version": "1.0.0",
///   "author": "Example Author",
///   "apiVersion": 1,
///   "library": "ExampleFlatRegionsPlugin",
///   "detectors": [{
///     "id": "example.flatregions",
///     "name": "the flat-region check",
///     "inputs": ["image", "video"],
///     "looksFor": "looks for patches with no texture or noise at all",
///     "flagMeaning": "Part of the image has no texture or noise, as filled or painted areas don't.",
///     "caveat": "Overexposed sky and studio backdrops can be this flat in untouched photos.",
///     "family": "other",
///     "reliability": 0.4,
///     "localizes": true
///   }]
/// }
/// ```
public struct PluginManifest: Codable, Equatable, Sendable {
    public static let fileName = "forensiclens-plugin.json"
    public static let currentManifestVersion = 1

    /// One detector the plugin provides.
    public struct Detector: Codable, Equatable, Sendable {
        /// Its identifier: namespaced, lowercase (`example.flatregions`).
        public let id: String
        /// How the narrative names it ("the flat-region check").
        public let name: String
        /// What it examines: any of "image", "video", "audio".
        public let inputs: [String]
        /// What it looks for, completing "<name> ..." in a sentence.
        public let looksFor: String
        /// What a flag from it means, as a sentence.
        public let flagMeaning: String
        /// When it flags untouched material, as a sentence.
        public let caveat: String
        /// The kind of trace it reads, as an `EvidenceFamily` name
        /// ("sensorNoise", "compressionHistory", ...). Default "other".
        public let family: String?
        /// How far its flags can be trusted, 0.05 to 1. Default 0.5.
        public let reliability: Double?
        /// The highest score it can produce, 1 to 100. Default 100.
        public let scoreCeiling: Double?
        /// Whether its regions point at specific places. Default false.
        public let localizes: Bool?

        public init(id: String, name: String, inputs: [String], looksFor: String, flagMeaning: String, caveat: String,
                    family: String? = nil, reliability: Double? = nil, scoreCeiling: Double? = nil, localizes: Bool? = nil) {
            self.id = id
            self.name = name
            self.inputs = inputs
            self.looksFor = looksFor
            self.flagMeaning = flagMeaning
            self.caveat = caveat
            self.family = family
            self.reliability = reliability
            self.scoreCeiling = scoreCeiling
            self.localizes = localizes
        }
    }

    /// The manifest format's version (currently 1).
    public let manifestVersion: Int
    /// The plugin's own identifier, unique among plugins (`com.example.flatregions`).
    public let identifier: String
    public let name: String
    public let version: String
    public let author: String
    /// The plugin API version the plugin was built for (`PluginAPIVersion`).
    public let apiVersion: Int
    /// The library's base name: `ExampleFlatRegionsPlugin` means
    /// `libExampleFlatRegionsPlugin.dylib` on macOS and `.so` on Linux, in
    /// the manifest's directory.
    public let library: String
    public let description: String?
    public let detectors: [Detector]

    public init(manifestVersion: Int = PluginManifest.currentManifestVersion, identifier: String, name: String, version: String, author: String,
                apiVersion: Int, library: String, description: String? = nil, detectors: [Detector]) {
        self.manifestVersion = manifestVersion
        self.identifier = identifier
        self.name = name
        self.version = version
        self.author = author
        self.apiVersion = apiVersion
        self.library = library
        self.description = description
        self.detectors = detectors
    }
}
