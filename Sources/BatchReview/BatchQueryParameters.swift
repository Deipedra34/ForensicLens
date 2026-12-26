import Foundation

/// A query parameter that doesn't make sense.
public struct BatchQueryError: Error, Equatable, CustomStringConvertible {
    public let description: String

    init(_ description: String) {
        self.description = description
    }
}

extension BatchQuery {
    /// Reads a query from its text parameters. One that's missing or empty
    /// keeps its default.
    ///
    /// - Parameter value: Looks a parameter up by name.
    /// - Throws: `BatchQueryError` for a value that isn't valid, instead of
    ///   ignoring it and showing files the caller meant to leave out.
    public init(parameters value: (String) -> String?) throws {
        self.init()
        func text(_ name: String) -> String? {
            value(name).flatMap { $0.isEmpty ? nil : $0 }
        }
        if let raw = text("sort") { sort = try Self.choice(raw, for: "sort") }
        if let raw = text("order") { order = try Self.choice(raw, for: "order") }
        if let raw = text("kind") { kind = try Self.choice(raw, for: "kind") }
        if let raw = text("minScore") { minimumScore = try Self.score(raw, for: "minScore") }
        if let raw = text("maxScore") { maximumScore = try Self.score(raw, for: "maxScore") }
        if let minimumScore, let maximumScore, minimumScore > maximumScore {
            throw BatchQueryError("minScore can't be greater than maxScore")
        }
        detector = text("detector")
    }

    private static func choice<Choice: RawRepresentable & CaseIterable>(_ raw: String, for name: String) throws -> Choice where Choice.RawValue == String {
        guard let choice = Choice(rawValue: raw) else {
            let choices = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw BatchQueryError("\(name) must be one of \(choices)")
        }
        return choice
    }

    private static func score(_ raw: String, for name: String) throws -> Double {
        guard let score = Double(raw), (0...100).contains(score) else {
            throw BatchQueryError("\(name) must be a number from 0 to 100")
        }
        return score
    }
}
