import BatchReview
import Foundation
import JobQueue
import Vapor

/// One file of a batch, as the API returns it: the analysis in `summary`,
/// the reviewer's decision apart from it in `review`.
struct BatchFileResponse: Content, Equatable {
    var id: UUID
    var name: String
    var kind: BatchFileKind?
    var size: Int
    var status: JobStatus
    var submittedAt: Date
    var finishedAt: Date?
    var summary: AnalysisSummary?
    /// Why it failed, when it did.
    var error: ErrorResponse.Detail?
    var review: Review

    init(_ file: BatchFile, review: Review) {
        id = file.id
        name = file.name
        kind = file.kind
        size = file.size
        status = file.status
        submittedAt = file.submittedAt
        finishedAt = file.finishedAt
        summary = file.summary
        error = file.failure.map { ErrorResponse.Detail(code: $0.code, message: $0.message) }
        self.review = review
    }
}

/// The body of a `PUT .../review` answer: the decision as it was recorded.
struct ReviewResponse: Content, Equatable {
    var review: Review
}

/// A batch without its files, for the list of batches.
struct BatchOverviewResponse: Content, Equatable {
    var id: UUID
    var createdAt: Date
    /// When it's deleted. Missing while a file is unfinished (the time
    /// starts after the last one) and when batches are kept.
    var expiresAt: Date?
    var fileCount: Int
    /// Files whose analysis has ended, successfully or not.
    var finishedCount: Int
    /// Files the reviewer has decided about.
    var reviewedCount: Int

    init(_ batch: ReviewBatch, timeToLive: TimeInterval?) {
        id = batch.id
        createdAt = batch.createdAt
        expiresAt = timeToLive.flatMap { batch.settledAt?.addingTimeInterval($0) }
        fileCount = batch.files.count
        finishedCount = batch.files.filter(\.status.isFinished).count
        reviewedCount = batch.files.filter { batch.review(of: $0.id).status != .unreviewed }.count
    }
}

/// The body of `GET /batches`.
struct BatchListResponse: Content, Equatable {
    var batches: [BatchOverviewResponse]
}

/// The body of `POST /batches` and `GET /batches/{id}`.
struct BatchResponse: Content, Equatable {
    struct Limits: Content, Equatable {
        var maxFiles: Int
        var maxUploadBytes: Int
    }

    struct Detector: Content, Equatable {
        var id: String
        var name: String
    }

    var batch: BatchOverviewResponse
    var limits: Limits
    /// Every detector that ran on any file, to filter by.
    var detectors: [Detector]
    /// The files that match the query, sorted by it.
    var files: [BatchFileResponse]
}
