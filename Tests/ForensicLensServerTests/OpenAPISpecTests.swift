import Foundation
import ForensicLens
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Keeps openapi.yaml honest: every route the server registers is
/// documented with its method, nothing documented is missing from the
/// server, and every `$ref` points at a component that exists.
@Suite struct OpenAPISpecTests {
    static var specification: String {
        get throws {
            // Tests/ForensicLensServerTests/OpenAPISpecTests.swift -> repository root.
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent("openapi.yaml"), encoding: .utf8)
        }
    }

    /// "METHOD /path" for each operation in the spec, with path
    /// parameters written as `:name`, the way Vapor writes them.
    static func documentedOperations(in spec: String) -> Set<String> {
        var operations = Set<String>()
        var currentPath: String?
        var inPaths = false
        for line in spec.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == "paths:" { inPaths = true; continue }
            if inPaths, !line.hasPrefix(" "), !line.isEmpty { inPaths = false }
            guard inPaths else { continue }
            if line.hasPrefix("  /"), line.hasSuffix(":"), !line.hasPrefix("   ") {
                currentPath = String(line.dropFirst(2).dropLast())
                    .replacingOccurrences(of: "{", with: ":").replacingOccurrences(of: "}", with: "")
            } else if let path = currentPath, line.hasPrefix("    "), !line.hasPrefix("     "), line.hasSuffix(":") {
                let method = line.trimmingCharacters(in: .whitespaces).dropLast().uppercased()
                if ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) {
                    operations.insert("\(method) \(path)")
                }
            }
        }
        return operations
    }

    @Test func everyRouteIsDocumentedAndViceVersa() async throws {
        let spec = try Self.specification
        try await withApp(configure: { app in
            try await ForensicLensServer.configure(app, configuration: .forTests())
        }) { app in
            let registered = Set(app.routes.all.map { route in
                "\(route.method.rawValue) /" + route.path.map { "\($0)" }.joined(separator: "/")
            })
            let documented = Self.documentedOperations(in: spec)
            #expect(!documented.isEmpty)
            #expect(registered == documented)
        }
    }

    @Test func everyReferenceResolves() throws {
        let spec = try Self.specification
        let pattern = try NSRegularExpression(pattern: ##"\$ref: "#/components/([A-Za-z]+)/([A-Za-z]+)""##)
        let matches = pattern.matches(in: spec, range: NSRange(spec.startIndex..., in: spec))
        #expect(!matches.isEmpty)
        for match in matches {
            guard let sectionRange = Range(match.range(at: 1), in: spec), let nameRange = Range(match.range(at: 2), in: spec) else { continue }
            let section = String(spec[sectionRange])
            let name = String(spec[nameRange])
            guard let sectionStart = spec.range(of: "\n  \(section):\n") else {
                Issue.record("no components section \(section)")
                continue
            }
            let rest = spec[sectionStart.upperBound...]
            let sectionEnd = rest.range(of: "\n  [a-zA-Z]", options: .regularExpression)?.lowerBound ?? rest.endIndex
            #expect(rest[..<sectionEnd].contains("\n    \(name):\n") || rest.hasPrefix("    \(name):\n"), "\(section)/\(name)")
        }
    }

    @Test func theSpecMatchesTheVersion() throws {
        let spec = try Self.specification
        #expect(spec.contains("\n  version: \(ForensicLensVersion.current)\n"))
    }
}
