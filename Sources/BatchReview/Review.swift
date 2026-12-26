import Foundation

/// What the reviewer decided about a file.
public enum ReviewStatus: String, Sendable, Codable, CaseIterable {
    case unreviewed
    case cleared
    case needsAttention
}

/// A reviewer's decision about one file, with an optional note.
///
/// It's kept apart from the file and its analysis, and nothing in it feeds
/// back into them: a cleared file keeps its score and findings.
public struct Review: Sendable, Equatable, Codable {
    public let status: ReviewStatus
    /// Untrusted text: whatever shows it has to escape it.
    public let note: String
    /// When the decision was last changed; `nil` if it never was.
    public let updatedAt: Date?

    /// The review of a file nobody has looked at.
    public static let none = Review(status: .unreviewed, note: "", updatedAt: nil)

    public static let maximumNoteLength = 2000

    private init(status: ReviewStatus, note: String, updatedAt: Date?) {
        self.status = status
        self.note = note
        self.updatedAt = updatedAt
    }

    /// - Throws: `BatchReviewError.noteTooLong` for a note over
    ///   `maximumNoteLength`. It's refused rather than cut short, so a
    ///   reviewer never loses the end of a note without knowing.
    public init(status: ReviewStatus, note: String, at date: Date) throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // Scalars rather than characters: one character can be built from
        // any number of them.
        guard trimmed.unicodeScalars.count <= Self.maximumNoteLength else {
            throw BatchReviewError.noteTooLong(limit: Self.maximumNoteLength)
        }
        self.init(status: status, note: trimmed, updatedAt: date)
    }
}

/// What can go wrong when changing a batch.
public enum BatchReviewError: Error, Equatable, CustomStringConvertible {
    case unknownBatch(UUID)
    case unknownFile(UUID)
    case batchFull(limit: Int)
    case noteTooLong(limit: Int)

    public var description: String {
        switch self {
        case .unknownBatch(let id):
            return "no batch \"\(id.uuidString.lowercased())\" (it never existed, or it expired)"
        case .unknownFile(let id):
            return "no file \"\(id.uuidString.lowercased())\" in this batch"
        case .batchFull(let limit):
            return "the batch already has \(limit) file(s), the most this server accepts in one"
        case .noteTooLong(let limit):
            return "the note is longer than \(limit) characters"
        }
    }
}
