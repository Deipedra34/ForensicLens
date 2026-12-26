import Foundation

/// Files submitted together, and the reviewer's decisions about them.
///
/// A value type: a copy is a consistent snapshot. The reviews live in a
/// dictionary of their own instead of on the files, so recording a decision
/// can't touch an analysis result.
public struct ReviewBatch: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    /// In the order they were added.
    public private(set) var files: [BatchFile] = []
    /// By file id. String keys, so it's an ordinary object in JSON.
    private var reviews: [String: Review] = [:]

    public init(id: UUID = UUID(), createdAt: Date) {
        self.id = id
        self.createdAt = createdAt
    }

    public func file(_ id: UUID) -> BatchFile? {
        files.first { $0.id == id }
    }

    /// The review of a file, `Review.none` until there is one.
    public func review(of id: UUID) -> Review {
        reviews[Self.key(id)] ?? .none
    }

    /// - Throws: `BatchReviewError.batchFull` when it already has `limit` files.
    mutating func add(_ file: BatchFile, limit: Int) throws {
        guard files.count < limit else {
            throw BatchReviewError.batchFull(limit: limit)
        }
        files.append(file)
    }

    mutating func remove(_ id: UUID) {
        files.removeAll { $0.id == id }
        reviews.removeValue(forKey: Self.key(id))
    }

    /// Changes one file in place; an id that isn't here is ignored.
    mutating func update(_ id: UUID, _ change: (inout BatchFile) -> Void) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        change(&files[index])
    }

    /// - Throws: `BatchReviewError.unknownFile` for a file that isn't here.
    mutating func setReview(_ review: Review, for id: UUID) throws {
        guard file(id) != nil else { throw BatchReviewError.unknownFile(id) }
        reviews[Self.key(id)] = review
    }

    /// When the batch's retention time starts: when its last file finished,
    /// or when it was created if it has none. `nil` while a file is still
    /// queued or running, since an unfinished batch never expires. Reviewing
    /// doesn't restart it.
    public var settledAt: Date? {
        guard files.allSatisfy({ $0.status.isFinished }) else { return nil }
        return files.compactMap(\.finishedAt).max() ?? createdAt
    }

    /// Every detector that ran on any of the files, once each, in the order
    /// they first appear.
    public var detectors: [DetectorResult] {
        var seen = Set<String>()
        return files.flatMap { $0.summary?.detectors ?? [] }.filter { seen.insert($0.id).inserted }
    }

    private static func key(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }
}
