import Foundation
import JobQueue
import Vapor

/// The asynchronous flow, for video and audio (and images too, for clients
/// that want one flow for everything):
///
/// - `POST /analyze/async` accepts an upload and answers 202 with the new
///   job, or 503 when the queue is full.
/// - `GET /jobs/{id}` reports the job's status.
/// - `GET /jobs/{id}/report` returns the report once the job is complete.
struct JobsController: Sendable {
    let context: ServerContext

    /// Seconds a client is told to wait before retrying when the queue is full.
    static let retryAfterSeconds = 30

    func register(on routes: any RoutesBuilder) {
        let maxSize = ByteCount(value: context.configuration.maxUploadBytes)
        routes.on(.POST, "analyze", "async", body: .collect(maxSize: maxSize), use: submit)
        routes.get("jobs", ":id", use: status)
        routes.get("jobs", ":id", "report", use: report)
    }

    /// The report of a complete job; a 409 while it's queued or running,
    /// or when it failed, with a code saying which.
    @Sendable
    func report(_ request: Request) async throws -> Response {
        let record = try await self.record(for: request)
        switch record.status {
        case .complete:
            guard let output = record.output else {
                throw APIError(status: .internalServerError, code: "internal_error", message: "the job finished without a report")
            }
            return AnalyzeController.reportResponse(output.report, kind: output.kind)
        case .failed:
            throw APIError(status: .conflict, code: "job_failed",
                           message: "the job failed, so there's no report: \(record.failureReason ?? "unknown error")")
        case .queued, .running:
            throw APIError(status: .conflict, code: "job_not_finished",
                           message: "the job is still \(record.status.rawValue); poll \(JobStatusResponse.statusPath(for: record.id)) until it's complete")
        }
    }

    @Sendable
    func status(_ request: Request) async throws -> JobStatusResponse {
        let record = try await self.record(for: request)
        return JobStatusResponse(record, kind: await context.jobKinds.kind(for: record.id))
    }

    /// The record of the job named in the path, or a 404 for an id that
    /// isn't one (malformed, never submitted, or expired).
    private func record(for request: Request) async throws -> JobRecord<AnalysisResult> {
        let text = request.parameters.get("id") ?? ""
        guard let id = UUID(uuidString: text), let record = await context.queue.record(for: id) else {
            throw APIError.jobNotFound(text)
        }
        return record
    }

    @Sendable
    func submit(_ request: Request) async throws -> Response {
        let upload = try AnalyzeController.decodeUpload(request, maxBytes: context.configuration.maxUploadBytes)
        let uploads = context.uploads
        let url = try uploads.store(Data(buffer: upload.data), originalFilename: upload.filename)
        let kind: MediaKind
        do {
            kind = try AnalyzeController.detectKind(of: url, filename: upload.filename)
        } catch {
            uploads.remove(url)
            throw error
        }

        let context = context
        let record: JobRecord<AnalysisResult>
        do {
            // Kept reports are filed under their job's id.
            let jobID = UUID()
            record = try await context.queue.submit(id: jobID) {
                defer { uploads.remove(url) }
                let report = try await Blocking.run { try context.pipeline.analyze(at: url, kind: kind) }
                try context.persist(id: jobID, upload: url, report: report)
                return AnalysisResult(kind: kind, report: report)
            }
        } catch JobQueueError.queueFull(let capacity) {
            uploads.remove(url)
            var headers = HTTPHeaders()
            headers.add(name: .retryAfter, value: String(Self.retryAfterSeconds))
            throw APIError(status: .serviceUnavailable, code: "queue_full",
                           message: "the job queue is full (\(capacity) job(s) already waiting); retry later", headers: headers)
        }
        await context.jobKinds.set(kind, for: record.id)

        let response = Response(status: .accepted)
        response.headers.replaceOrAdd(name: .location, value: JobStatusResponse.statusPath(for: record.id))
        try response.content.encode(JobStatusResponse(record, kind: kind))
        return response
    }
}

/// The body of `POST /analyze/async` and `GET /jobs/{id}`.
struct JobStatusResponse: Content, Equatable {
    var id: UUID
    var status: JobStatus
    var kind: MediaKind?
    var submittedAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    /// Why the job failed, when it did.
    var error: String?
    /// Where to poll this job.
    var statusURL: String
    /// Where its report is, once it's complete.
    var reportURL: String?

    init(_ record: JobRecord<AnalysisResult>, kind: MediaKind?) {
        id = record.id
        status = record.status
        self.kind = record.output?.kind ?? kind
        submittedAt = record.submittedAt
        startedAt = record.startedAt
        finishedAt = record.finishedAt
        error = record.failureReason
        statusURL = Self.statusPath(for: record.id)
        reportURL = record.status == .complete ? Self.statusPath(for: record.id) + "/report" : nil
    }

    static func statusPath(for id: UUID) -> String {
        "/jobs/\(id.uuidString.lowercased())"
    }
}
