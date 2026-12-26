import Foundation
import JobQueue

/// What a file in a batch was recognized as.
public enum BatchFileKind: String, Sendable, Codable, CaseIterable {
    case image
    case video
    case audio
}

/// One file of a batch: what was uploaded, how far its analysis has got,
/// and its summary or why it failed. It holds nothing about the review.
public struct BatchFile: Sendable, Equatable, Codable, Identifiable {
    /// Why a file has no result.
    public struct Failure: Sendable, Equatable, Codable {
        /// Stable and machine-readable, like the API's error codes.
        public let code: String
        public let message: String

        public init(code: String, message: String) {
            self.code = code
            self.message = message
        }
    }

    /// Also the id of the file's job in the queue.
    public let id: UUID
    /// The uploaded file's name, for display only. Untrusted: whatever
    /// shows it has to escape it.
    public let name: String
    /// `nil` for a file that isn't a recognized format.
    public let kind: BatchFileKind?
    public let size: Int
    public let submittedAt: Date
    public private(set) var status: JobStatus = .queued
    public private(set) var finishedAt: Date?
    public private(set) var summary: AnalysisSummary?
    public private(set) var failure: Failure?

    public init(id: UUID = UUID(), name: String, kind: BatchFileKind?, size: Int, submittedAt: Date) {
        self.id = id
        self.name = Self.displayName(name)
        self.kind = kind
        self.size = size
        self.submittedAt = submittedAt
    }

    /// Each change applies only to a file that isn't finished, so a late or
    /// repeated notification can't overwrite a result.
    mutating func start() {
        guard status == .queued else { return }
        status = .running
    }

    mutating func complete(with summary: AnalysisSummary, at date: Date) {
        guard !status.isFinished else { return }
        status = .complete
        self.summary = summary
        finishedAt = date
    }

    mutating func fail(_ failure: Failure, at date: Date) {
        guard !status.isFinished else { return }
        status = .failed
        self.failure = failure
        finishedAt = date
    }

    static let maximumNameLength = 255

    /// `name` without its folders, control characters, and the invisible
    /// characters that reorder text (which can make "gpj.exe" read as
    /// "exe.jpg"), and at most `maximumNameLength` characters long.
    /// Everything else, markup included, is kept as it is: escaping is up
    /// to each output, which knows what it has to escape for.
    static func displayName(_ name: String) -> String {
        let base = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var scalars = String.UnicodeScalarView()
        for scalar in base.unicodeScalars.prefix(maximumNameLength) where !isHidden(scalar) {
            scalars.append(scalar)
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "unnamed file" : cleaned
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator:
            return true
        default:
            return scalar.properties.isBidiControl
        }
    }
}
