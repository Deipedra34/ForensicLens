import Foundation
import ForensicLens
import JobQueue
import Testing
@testable import BatchReview

/// Files, their progress, and the store holding the batches.
@Suite struct BatchStateTests {
    @Test func aFileMovesFromQueuedToComplete() {
        var file = BatchFile.example("a.jpg")
        #expect(file.status == .queued)
        file.start()
        #expect(file.status == .running)
        file.complete(with: .example(score: 40), at: at(5))
        #expect(file.status == .complete)
        #expect(file.finishedAt == at(5))
        #expect(file.summary?.score == 40)
    }

    @Test func aFinishedFileNeverChanges() {
        var file = BatchFile.finished("a.jpg", score: 40)
        let before = file
        file.start()
        file.fail(.init(code: "x", message: "late"), at: at(9))
        file.complete(with: .example(score: 99), at: at(9))
        #expect(file == before)
    }

    @Test func displayNamesLoseFoldersAndHiddenCharactersOnly() {
        #expect(BatchFile.displayName("/etc/../a.jpg") == "a.jpg")
        #expect(BatchFile.displayName("C:\\fakepath\\b.png") == "b.png")
        #expect(BatchFile.displayName("cat\u{202E}gpj.exe") == "catgpj.exe")
        #expect(BatchFile.displayName("a\u{0}\r\nb.jpg") == "ab.jpg")
        #expect(BatchFile.displayName("fotoğraf 📷 é.jpg") == "fotoğraf 📷 é.jpg")
        #expect(BatchFile.displayName("<b>x<b>.jpg") == "<b>x<b>.jpg")
        #expect(BatchFile.displayName("") == "unnamed file")
        #expect(BatchFile.displayName(String(repeating: "a", count: 999)).count == 255)
    }

    @Test func theSummaryKeepsNotApplicableApartFromClean() {
        let report = SuspicionScorer().score([
            AnalyzerFinding(analyzerID: "ela", score: 0, summary: "Not applicable: this isn't a JPEG", indicators: []),
            AnalyzerFinding(analyzerID: "clone", score: 90, summary: "Copied regions", indicators: []),
            AnalyzerFinding(analyzerID: "prnu", score: 0, summary: "Consistent", indicators: []),
        ])
        let summary = AnalysisSummary(report, catalog: .builtIn)
        #expect(summary.detectors.map(\.status) == [.notApplicable, .flagged, .clean])
        #expect(summary.fired.map(\.id) == ["clone"])
        #expect(summary.detectors[1].name == DetectorCatalog.builtIn.wording(for: "clone").name)
    }

    @Test func anInconclusiveReportHasNoScore() {
        var report = SuspicionScorer().score([])
        report.confidence = CalibratedConfidence(score: 0, verdict: CalibratedConfidence.inconclusiveVerdict, contributions: [])
        #expect(AnalysisSummary(report, catalog: .builtIn).score == nil)
    }

    @Test func theStoreEnforcesTheFileLimit() async throws {
        let store = try BatchStore(maximumFiles: 2)
        let batch = try await store.createBatch()
        try await store.add(.example("a"), to: batch.id)
        let second = BatchFile.example("b")
        try await store.add(second, to: batch.id)
        await #expect(throws: BatchReviewError.batchFull(limit: 2)) { try await store.add(.example("c"), to: batch.id) }
        // A refused job gives its place back.
        await store.remove(second.id, from: batch.id)
        try await store.add(.example("c"), to: batch.id)
        #expect(try await store.batch(batch.id).files.map(\.name) == ["a", "c"])
    }

    @Test func anUnknownBatchIsAnError() async throws {
        let store = try BatchStore(maximumFiles: 2)
        let id = UUID()
        await #expect(throws: BatchReviewError.unknownBatch(id)) { try await store.batch(id) }
        await #expect(throws: BatchReviewError.unknownBatch(id)) { try await store.add(.example("a"), to: id) }
    }

    @Test func oneFailureLeavesTheOtherFilesAlone() async throws {
        let store = try BatchStore(maximumFiles: 5)
        let batch = try await store.createBatch()
        let (good, bad) = (BatchFile.example("good"), BatchFile.example("bad"))
        try await store.add(good, to: batch.id)
        try await store.add(bad, to: batch.id)
        await store.start(bad.id, in: batch.id)
        await store.fail(bad.id, in: batch.id, .init(code: "analysis_failed", message: "corrupt"))
        await store.start(good.id, in: batch.id)
        await store.complete(good.id, in: batch.id, summary: .example(score: 10), report: Data("{}".utf8))

        let files = try await store.batch(batch.id).files
        #expect(files.map(\.status) == [.complete, .failed])
        #expect(files[1].failure?.message == "corrupt")
        #expect(try await store.report(for: good.id) == Data("{}".utf8))
        #expect(try await store.report(for: bad.id) == nil)
    }

    @Test func aBatchExpiresAfterItsLastFileFinished() async throws {
        let clock = TestClock()
        let store = try BatchStore(maximumFiles: 5, now: { clock.now })
        let batch = try await store.createBatch()
        let (first, last) = (BatchFile.example("first"), BatchFile.example("last"))
        try await store.add(first, to: batch.id)
        try await store.add(last, to: batch.id)
        await store.complete(first.id, in: batch.id, summary: .example(score: 1), report: Data())
        // Unfinished, so it never expires.
        #expect(await store.purge(settledBefore: at(1_000_000)).isEmpty)

        clock.advance(by: 100)
        await store.complete(last.id, in: batch.id, summary: .example(score: 1), report: Data())
        clock.advance(by: 50)
        // Reviewing doesn't extend it.
        try await store.review(first.id, in: batch.id, status: .cleared, note: "")
        #expect(await store.purge(settledBefore: at(100)).isEmpty)
        #expect(await store.purge(settledBefore: at(101)) == [batch.id])
        #expect(try await store.report(for: first.id) == nil)
        await #expect(throws: BatchReviewError.unknownBatch(batch.id)) { try await store.batch(batch.id) }
    }

    @Test func anEmptyBatchExpiresToo() async throws {
        let store = try BatchStore(maximumFiles: 5, now: { at(0) })
        let batch = try await store.createBatch()
        #expect(await store.purge(settledBefore: at(1)) == [batch.id])
    }

    @Test func aStorageKeepsBatchesAcrossRestarts() async throws {
        let storage = MemoryStorage()
        let store = try BatchStore(maximumFiles: 5, storage: storage)
        let batch = try await store.createBatch()
        let (done, interrupted) = (BatchFile.example("done"), BatchFile.example("interrupted"))
        try await store.add(done, to: batch.id)
        try await store.add(interrupted, to: batch.id)
        await store.complete(done.id, in: batch.id, summary: .example(score: 70), report: Data())
        await store.start(interrupted.id, in: batch.id)
        try await store.review(done.id, in: batch.id, status: .needsAttention, note: "look again")
        #expect(await store.purge(settledBefore: .distantFuture).isEmpty)
        storage.setReport(Data("kept".utf8), for: done.id)

        let restarted = try BatchStore(maximumFiles: 5, storage: storage)
        let restored = try await restarted.batch(batch.id)
        #expect(restored.files.map(\.status) == [.complete, .failed])
        #expect(restored.files[1].failure?.code == "interrupted")
        #expect(restored.review(of: done.id).note == "look again")
        #expect(try await restarted.report(for: done.id) == Data("kept".utf8))
    }
}
