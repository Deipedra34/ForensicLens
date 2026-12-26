import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Plugin detectors in the server. They need the example plugin's library
/// (`swift build --product ExampleFlatRegionsPlugin`) and the helper it runs
/// in; like the CLI's plugin tests, these skip without them unless
/// FORENSICLENS_REQUIRE_PLUGINS=1, as in CI.
@Suite struct PluginBatchTests {
    /// The build's products, found by looking for the plugin helper upwards
    /// from the test bundle.
    static let products: URL? = {
        final class Anchor {}
        var directory = Bundle(for: Anchor.self).bundleURL
        for _ in 0..<4 {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("forensiclens-plugin-host").path) { return directory }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }()

    static var library: URL? {
        #if os(macOS)
        let name = "libExampleFlatRegionsPlugin.dylib"
        #else
        let name = "libExampleFlatRegionsPlugin.so"
        #endif
        return products?.appendingPathComponent(name)
    }

    static let isAvailable = library.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    static let isRequired = ProcessInfo.processInfo.environment["FORENSICLENS_REQUIRE_PLUGINS"] == "1"

    @Test(.enabled(if: isAvailable || isRequired, "the example plugin isn't built"))
    func aPluginsResultsLookLikeTheBuiltInOnes() async throws {
        let library = try #require(Self.library)
        let host = try #require(Self.products).appendingPathComponent("forensiclens-plugin-host")
        let plugins = TestFiles.temporaryDirectory("plugins")
        defer { try? FileManager.default.removeItem(at: plugins) }
        let folder = plugins.appendingPathComponent("flatregions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: library, to: folder.appendingPathComponent(library.lastPathComponent))
        try FileManager.default.copyItem(at: DashboardAssetTests.root.appendingPathComponent("Examples/FlatRegionsPlugin/forensiclens-plugin.json"),
                                         to: folder.appendingPathComponent("forensiclens-plugin.json"))

        var configuration = ServerConfiguration.forTests()
        configuration.pluginsDirectory = plugins.path
        var environment = ProcessInfo.processInfo.environment
        environment["FORENSICLENS_PLUGIN_HOST"] = host.path
        // Noise with untextured gray rows in it, which the plugin exists to flag.
        var flat = TestFiles.noiseImage(width: 64, height: 64)
        flat.replaceSubrange((flat.count - 16 * 64 * 3)..., with: [UInt8](repeating: 120, count: 16 * 64 * 3))

        try await withServer(configuration, environment: environment) { client, _ in
            let id = try await client.createBatch()
            try await client.addFile("flat.ppm", flat, to: id)
            let batch = try await client.waitForBatch(id, query: "detector=example.flatregions")
            #expect(batch.detectors.contains { $0.id == "example.flatregions" && $0.name == "the flat-region check (example plugin)" })
            let result = batch.files.first?.summary?.detectors.first { $0.id == "example.flatregions" }
            #expect(result?.status == .flagged)
        }
    }

    @Test func noPluginRunsUnlessAsked() async throws {
        try await withServer(environment: ["FORENSICLENS_PLUGINS": "/nonexistent"]) { _, context in
            #expect(context.pipeline.plugins.detectors.isEmpty)
            #expect(context.pipeline.plugins.problems.isEmpty)
        }
    }
}
