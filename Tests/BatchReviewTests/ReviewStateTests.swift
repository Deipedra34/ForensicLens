import Foundation
import Testing
@testable import BatchReview

/// Reviewer decisions, and that they never touch the analysis.
@Suite struct ReviewStateTests {
    @Test func filesStartUnreviewed() throws {
        let file = BatchFile.finished("a", score: 90)
        let batch = try ReviewBatch.example([file])
        #expect(batch.review(of: file.id) == .none)
        #expect(batch.review(of: file.id).status == .unreviewed)
    }

    @Test(arguments: ReviewStatus.allCases)
    func aDecisionNeverChangesTheFile(status: ReviewStatus) throws {
        let file = BatchFile.finished("a", score: 90, fired: ["clone"])
        var batch = try ReviewBatch.example([file])
        try batch.setReview(Review(status: status, note: "score should be 0", at: at(3)), for: file.id)
        #expect(batch.files == [file])
        #expect(batch.review(of: file.id).status == status)
        #expect(batch.review(of: file.id).updatedAt == at(3))
    }

    @Test func theLatestDecisionWins() async throws {
        let store = try BatchStore(maximumFiles: 1)
        let batch = try await store.createBatch()
        let file = BatchFile.example("a")
        try await store.add(file, to: batch.id)
        try await store.review(file.id, in: batch.id, status: .needsAttention, note: "hm")
        try await store.review(file.id, in: batch.id, status: .cleared, note: "")
        let review = try await store.batch(batch.id).review(of: file.id)
        #expect(review.status == .cleared)
        #expect(review.note.isEmpty)
    }

    @Test func aFileThatIsNotInTheBatchCantBeReviewed() async throws {
        let store = try BatchStore(maximumFiles: 1)
        let batch = try await store.createBatch()
        let stranger = UUID()
        await #expect(throws: BatchReviewError.unknownFile(stranger)) {
            try await store.review(stranger, in: batch.id, status: .cleared, note: "")
        }
    }

    @Test func aLongNoteIsRefusedNotCut() throws {
        let longest = String(repeating: "é", count: Review.maximumNoteLength)
        #expect(try Review(status: .cleared, note: longest, at: at(0)).note == longest)
        #expect(throws: BatchReviewError.noteTooLong(limit: Review.maximumNoteLength)) {
            try Review(status: .cleared, note: longest + "x", at: at(0))
        }
    }

    @Test func aDecisionThatCantBeSavedIsNotKept() async throws {
        let storage = MemoryStorage()
        let store = try BatchStore(maximumFiles: 1, storage: storage)
        let batch = try await store.createBatch()
        let file = BatchFile.example("a")
        try await store.add(file, to: batch.id)
        storage.setFailing(true)
        await #expect(throws: MemoryStorage.Full.self) {
            try await store.review(file.id, in: batch.id, status: .cleared, note: "")
        }
        #expect(try await store.batch(batch.id).review(of: file.id) == .none)
    }
}
