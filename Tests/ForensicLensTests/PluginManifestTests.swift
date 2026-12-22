import XCTest
import ForensicLens
import ForensicLensPluginAPI
@testable import ForensicLensPlugins

/// Plugin manifests: valid ones with their defaults, malformed ones, ones
/// for an incompatible API version, and each field rule -- each rejected
/// with a message that says what's wrong.
final class PluginManifestTests: XCTestCase {
    static let validJSON = #"""
    {
      "manifestVersion": 1,
      "identifier": "com.example.flatregions",
      "name": "Flat Regions",
      "version": "1.2.0",
      "author": "Example Author",
      "apiVersion": 1,
      "library": "ExampleFlatRegionsPlugin",
      "description": "Finds textureless patches.",
      "detectors": [
        {
          "id": "example.flatregions",
          "name": "the flat-region check",
          "inputs": ["image", "video"],
          "looksFor": "looks for patches with no texture or noise at all",
          "flagMeaning": "Part of the image has no texture or noise.",
          "caveat": "Overexposed sky can be this flat.",
          "family": "sensorNoise",
          "reliability": 0.4,
          "localizes": true
        },
        {
          "id": "example.clipping",
          "name": "the clipping check",
          "inputs": ["audio"],
          "looksFor": "looks for stretches of clipped audio",
          "flagMeaning": "Part of the recording is clipped.",
          "caveat": "Loud recordings clip on their own."
        }
      ]
    }
    """#

    private func manifest(_ edit: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.validJSON.utf8)) as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func detector(_ edit: (inout [String: Any]) -> Void) throws -> Data {
        try manifest { object in
            var detectors = object["detectors"] as? [[String: Any]] ?? []
            edit(&detectors[0])
            object["detectors"] = detectors
        }
    }

    private func assertRejected(_ data: Data, _ expected: PluginManifestError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try PluginManifestValidator.parse(data), file: file, line: line) { error in
            XCTAssertEqual(error as? PluginManifestError, expected, file: file, line: line)
        }
    }

    // MARK: - Valid

    func testAValidManifestIsReadWithItsDefaults() throws {
        let validated = try PluginManifestValidator.parse(Data(Self.validJSON.utf8))
        XCTAssertEqual(validated.manifest.name, "Flat Regions")
        XCTAssertEqual(validated.manifest.version, "1.2.0")
        XCTAssertEqual(validated.detectors.map(\.identifier), ["example.flatregions", "example.clipping"])

        let flat = validated.detectors[0]
        XCTAssertEqual(flat.inputKinds, [.image, .video])
        XCTAssertEqual(flat.profile, DetectorProfile(analyzerID: "example.flatregions", family: .sensorNoise, scoreCeiling: 100, localizes: true,
                                                     reliability: 0.4, reliabilityNote: "Declared by the plugin that provides it."))
        XCTAssertEqual(flat.wording.name, "the flat-region check")

        let clipping = validated.detectors[1]
        XCTAssertEqual(clipping.inputKinds, [.audio])
        XCTAssertEqual(clipping.profile.family, .other, "default family")
        XCTAssertEqual(clipping.profile.reliability, 0.5, "default reliability")
        XCTAssertEqual(clipping.profile.scoreCeiling, 100)
        XCTAssertFalse(clipping.profile.localizes)
    }

    // MARK: - Malformed

    func testMalformedManifestsAreRejected() throws {
        assertRejected(Data("not json".utf8), .malformed("\(try errorText(Data("not json".utf8)))"))
        assertRejected(try manifest { $0["name"] = nil }, .malformed("the required field \"name\" is missing"))
        assertRejected(try manifest { $0["apiVersion"] = "one" }, .malformed("apiVersion has the wrong type"))
        assertRejected(try detector { $0["inputs"] = "image" }, .malformed("detectors[0].inputs has the wrong type"))
    }

    /// Whatever the JSON decoder says about `data`, for the one case whose wording is the decoder's.
    private func errorText(_ data: Data) throws -> String {
        do {
            _ = try JSONDecoder().decode(PluginManifest.self, from: data)
            return ""
        } catch {
            return "\(error)"
        }
    }

    // MARK: - Versions

    func testAnIncompatibleAPIVersionIsRejectedBeforeAnythingElse() throws {
        assertRejected(try manifest { $0["apiVersion"] = 2; $0["library"] = "../../evil" }, .incompatibleAPIVersion(required: 2, supported: 1...1))
        assertRejected(try manifest { $0["apiVersion"] = 0 }, .incompatibleAPIVersion(required: 0, supported: 1...1))
        XCTAssertTrue("\(PluginManifestError.incompatibleAPIVersion(required: 2, supported: 1...1))".contains("targets plugin API version 2, but this version of ForensicLens supports 1"))
        assertRejected(try manifest { $0["manifestVersion"] = 7 }, .unsupportedManifestVersion(7))
    }

    // MARK: - Field rules

    func testPluginFieldsAreChecked() throws {
        assertRejected(try manifest { $0["identifier"] = "Com.Example" }, .invalidField(field: "identifier", reason: "must be 1-64 lowercase letters, digits, '.', '-', or '_', starting with a letter or digit"))
        assertRejected(try manifest { $0["name"] = "  " }, .invalidField(field: "name", reason: "must not be empty"))
        assertRejected(try manifest { $0["version"] = "1.0 beta" }, .invalidField(field: "version", reason: "must not contain spaces"))
        assertRejected(try manifest { $0["detectors"] = [] as [Any] }, .invalidField(field: "detectors", reason: "must list at least one detector"))
        for library in ["../evil", "/usr/lib/libevil", "sub/dir", ".hidden", ""] {
            assertRejected(try manifest { $0["library"] = library },
                           .invalidField(field: "library", reason: "must be a library base name in the manifest's directory, with no path"))
        }
    }

    func testDetectorFieldsAreChecked() throws {
        assertRejected(try detector { $0["id"] = "flatregions" }, .invalidField(field: "detectors[0].id", reason: "must be namespaced with a dot, like \"yourplugin.flatregions\""))
        assertRejected(try detector { $0["id"] = "x.Y" }, .invalidField(field: "detectors[0].id", reason: "must be 1-64 lowercase letters, digits, '.', '-', or '_', starting with a letter or digit"))
        assertRejected(try detector { $0["inputs"] = [] as [String] }, .invalidField(field: "detectors[0].inputs", reason: "must list at least one of image, video, audio"))
        assertRejected(try detector { $0["inputs"] = ["image", "text"] }, .invalidField(field: "detectors[0].inputs", reason: "has \"text\"; use image, video, or audio"))
        assertRejected(try detector { $0["reliability"] = 3 }, .invalidField(field: "detectors[0].reliability", reason: "must be between 0.05 and 1"))
        assertRejected(try detector { $0["scoreCeiling"] = 0 }, .invalidField(field: "detectors[0].scoreCeiling", reason: "must be between 1 and 100"))
        assertRejected(try detector { $0["caveat"] = "" }, .invalidField(field: "detectors[0].caveat", reason: "must not be empty"))
        XCTAssertThrowsError(try PluginManifestValidator.parse(try detector { $0["family"] = "vibes" })) { error in
            XCTAssertTrue("\(error)".contains("detectors[0].family is \"vibes\"; use one of"), "\(error)")
        }
    }

    func testDetectorsCantTakeBuiltInOrRepeatedIdentifiers() throws {
        XCTAssertTrue(PluginManifestValidator.reservedIdentifiers.isSuperset(of: ["clone", "prnu", "gop", "audiosplice"]))
        let duplicated = try manifest { object in
            var detectors = object["detectors"] as? [[String: Any]] ?? []
            detectors[1]["id"] = "example.flatregions"
            object["detectors"] = detectors
        }
        assertRejected(duplicated, .duplicateDetector("example.flatregions"))
    }
}
