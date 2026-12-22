import Foundation
import XCTest
@testable import ForensicLensPlugins

/// Finding the plugin libraries and helper the build produced, and laying
/// out plugins directories for the plugin tests.
///
/// The plugin libraries are SwiftPM dynamic library products, built with
/// `swift build --product ForensicLensTestPlugin` (and
/// `ExampleFlatRegionsPlugin`) before `swift test`. Without them the tests
/// that load a real library skip, unless `FORENSICLENS_REQUIRE_PLUGINS=1`
/// is set -- as CI does -- in which case they fail.
enum PluginTestSupport {
    static var required: Bool {
        ProcessInfo.processInfo.environment["FORENSICLENS_REQUIRE_PLUGINS"] == "1"
    }

    /// The build's products directory (`.build/debug`), where the test bundle,
    /// the helper executable, and the plugin libraries all end up.
    static var productsDirectory: URL {
        final class Anchor {}
        // On macOS the tests are a bundle inside .build/debug; on Linux the
        // bundle's URL is .build/debug itself. Walk up until the helper is there.
        var directory = Bundle(for: Anchor.self).bundleURL
        for _ in 0..<4 {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(PluginHostLocator.executableName).path) {
                return directory
            }
            directory = directory.deletingLastPathComponent()
        }
        return Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent()
    }

    static var hostExecutable: URL {
        productsDirectory.appendingPathComponent(PluginHostLocator.executableName)
    }

    /// The built library of product `name`, or a skip (a failure when required).
    static func library(_ name: String) throws -> URL {
        let url = productsDirectory.appendingPathComponent(PluginLibraryFile.fileName(for: name))
        guard FileManager.default.fileExists(atPath: url.path) else {
            let message = "\(url.lastPathComponent) isn't built; run swift build --product \(name) first"
            if required { throw XCTSkipFailure(message: message) }
            throw XCTSkip(message)
        }
        return url
    }

    struct XCTSkipFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    /// The manifest of the test plugin, with `edit` applied to its JSON object.
    static func testManifest(identifier: String = "org.forensiclens.testplugin", _ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        func detector(_ id: String, _ inputs: [String]) -> [String: Any] {
            ["id": id, "name": "the \(id) check", "inputs": inputs, "looksFor": "looks for test conditions",
             "flagMeaning": "A test condition was found.", "caveat": "It's a test."]
        }
        var object: [String: Any] = [
            "manifestVersion": 1, "identifier": identifier, "name": "Test Plugin", "version": "0.1.0",
            "author": "ForensicLens tests", "apiVersion": 1, "library": "ForensicLensTestPlugin",
            "detectors": [
                detector("test.ok", ["image", "video", "audio"]), detector("test.slow", ["image"]), detector("test.crash", ["image"]),
                detector("test.throws", ["image"]), detector("test.notapplicable", ["image"]),
            ],
        ]
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// A new plugins directory holding `plugins`: (folder name, manifest, library to copy).
    static func pluginsDirectory(_ plugins: [(name: String, manifest: Data, library: URL)]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)")
        for plugin in plugins {
            let directory = root.appendingPathComponent(plugin.name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try plugin.manifest.write(to: directory.appendingPathComponent(PluginManifest.fileName))
            let manifest = try JSONDecoder().decode(PluginManifest.self, from: plugin.manifest)
            try FileManager.default.copyItem(at: plugin.library, to: directory.appendingPathComponent(PluginLibraryFile.fileName(for: manifest.library)))
        }
        return root
    }
}
