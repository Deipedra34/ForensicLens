import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// The dashboard's own files: what's served, under which policy, and that
/// they stick to it.
@Suite struct DashboardAssetTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let assets = root.appendingPathComponent("Sources/ForensicLensServer/Dashboard/Assets")

    static var sources: [(name: String, text: String)] {
        get throws {
            try FileManager.default.contentsOfDirectory(atPath: assets.path).sorted()
                .filter { !$0.hasPrefix(".") }
                .map { ($0, try String(contentsOf: assets.appendingPathComponent($0), encoding: .utf8)) }
        }
    }

    @Test func everyFileIsServedAsItIsInTheRepository() async throws {
        try await withServer { client, _ in
            for (name, text) in try Self.sources {
                let path = name == "index.html" ? "dashboard" : "dashboard/\(name)"
                let response = try await client.sendRequest(.GET, path)
                #expect(response.status == .ok, "\(name)")
                #expect(String(buffer: response.body) == text, "\(name)")
            }
            for path in ["dashboard/nothing.js", "dashboard/..%2f..%2fPackage.swift", "dashboard/index.html"] {
                #expect(try await client.sendRequest(.GET, path).status == .notFound)
            }
        }
    }

    @Test func thePolicyAllowsOnlyThisServersOwnFiles() async throws {
        try await withServer { client, _ in
            // Pages, data and errors alike.
            for path in ["dashboard", "dashboard/app.js", "batches", "batches/nothing"] {
                let headers = try await client.sendRequest(.GET, path).headers
                let policy = try #require(headers.first(name: .contentSecurityPolicy))
                for directive in ["default-src 'none'", "script-src 'self'", "frame-ancestors 'none'", "require-trusted-types-for 'script'"] {
                    #expect(policy.contains(directive))
                }
                #expect(!policy.contains("unsafe") && !policy.contains("http") && !policy.contains("*"))
                #expect(headers.first(name: .xContentTypeOptions) == "nosniff")
                #expect(headers.first(name: .cacheControl) == "no-store")
            }
        }
    }

    @Test func noScriptTurnsTextIntoMarkupOrCode() throws {
        let unsafe = ["innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "DOMParser", "createContextualFragment",
                      "srcdoc", "eval(", "new Function", "javascript:"]
        for (name, text) in try Self.sources {
            for word in unsafe {
                #expect(!text.contains(word), "\(name) uses \(word)")
            }
        }
    }

    @Test func nothingIsLoadedFromAnotherSite() throws {
        for (name, text) in try Self.sources {
            // The one address allowed is SVG's name, which is never fetched.
            let rest = text.replacingOccurrences(of: "http://www.w3.org/2000/svg", with: "")
            #expect(!rest.contains("http://") && !rest.contains("https://") && !rest.contains("@import") && !rest.contains("url("), "\(name)")
        }
    }

    /// The copy exists because the server's build, unlike the demo's, can
    /// only embed files from its own folder.
    @Test func theImageReaderMatchesTheWebDemos() throws {
        let demo = try String(contentsOf: Self.root.appendingPathComponent("web/pnm.js"), encoding: .utf8)
        #expect(try Self.sources.first { $0.name == "pnm.js" }?.text == demo)
    }
}
