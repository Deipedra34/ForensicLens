import BatchReview
import ForensicLens
import Foundation
import JobQueue
import VideoForensics
import AudioForensics

extension AnalysisPipeline {
    /// What an encoded report says, in short. An image's report is the
    /// findings themselves; a video's or a recording's holds them under
    /// `report`.
    func summary(of result: AnalysisResult) throws -> AnalysisSummary {
        struct MediaReport: Decodable {
            let report: ForensicReport
        }
        let decoder = JSONDecoder()
        switch result.kind {
        case .image:
            return AnalysisSummary(try decoder.decode(ForensicReport.self, from: result.report), catalog: plugins.catalog())
        case .video, .audio:
            return AnalysisSummary(try decoder.decode(MediaReport.self, from: result.report).report,
                                   catalog: plugins.catalog(adding: VideoDetectors.catalog))
        }
    }
}

extension BatchFileKind {
    init(_ kind: MediaKind) {
        switch kind {
        case .image: self = .image
        case .video: self = .video
        case .audio: self = .audio
        }
    }
}

extension ServerContext {
    /// Adds an upload to a batch and queues its analysis.
    ///
    /// A file that isn't a format ForensicLens knows still becomes part of
    /// the batch, as a failed one: the reviewer should see that it was
    /// submitted and why it has no result.
    ///
    /// - Returns: The file as the batch now has it.
    /// - Throws: When the batch is unknown or full, or the queue is. Nothing
    ///   is added to the batch then.
    func addToBatch(_ batchID: UUID, name: String, bytes: Data) async throws -> BatchFile {
        // Checked before the upload is written anywhere; `add` checks again.
        let batch = try await batches.batch(batchID)
        guard batch.files.count < batches.maximumFiles else {
            throw BatchReviewError.batchFull(limit: batches.maximumFiles)
        }
        let url = try uploads.store(bytes, originalFilename: name)
        let kind = MediaKind.detect(fileAt: url.path)
        let file = BatchFile(name: name, kind: kind.map(BatchFileKind.init), size: bytes.count, submittedAt: Date())
        do {
            try await batches.add(file, to: batchID)
        } catch {
            uploads.remove(url)
            throw error
        }

        guard let kind else {
            uploads.remove(url)
            await batches.fail(file.id, in: batchID, BatchFile.Failure(
                code: "unsupported_media_type", message: "This isn't an image, video, or audio format ForensicLens recognizes."))
            return try await batches.batch(batchID).file(file.id) ?? file
        }
        do {
            _ = try await submitJob(id: file.id, upload: url, kind: kind, observer: observer(for: file, in: batchID, upload: url))
        } catch {
            await batches.remove(file.id, from: batchID)
            throw error
        }
        return try await batches.batch(batchID).file(file.id) ?? file
    }

    private func observer(for file: BatchFile, in batchID: UUID, upload url: URL) -> JobObserver {
        JobObserver(started: { [batches] in
            await batches.start(file.id, in: batchID)
        }, finished: { [batches, pipeline] result in
            do {
                let output = try result.get()
                await batches.complete(file.id, in: batchID, summary: try pipeline.summary(of: output), report: output.report)
            } catch {
                // Errors name the file they're about by its temporary path,
                // which means nothing to the reviewer.
                let message = String(describing: error).replacingOccurrences(of: url.path, with: file.name)
                let code = error is PersistenceError ? "persistence_failed" : "analysis_failed"
                await batches.fail(file.id, in: batchID, BatchFile.Failure(code: code, message: message))
            }
        })
    }
}
