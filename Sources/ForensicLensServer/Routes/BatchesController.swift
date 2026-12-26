import BatchReview
import Foundation
import Vapor

/// The review dashboard's API:
///
/// - `POST /batches` starts a batch, `GET /batches` lists them.
/// - `POST /batches/{id}/files` adds one file and queues its analysis.
/// - `GET /batches/{id}` returns the files, sorted and filtered.
/// - `GET /batches/{id}/files/{fileID}/report` returns one file's report.
/// - `PUT /batches/{id}/files/{fileID}/review` records the reviewer's decision.
/// - `GET /batches/{id}/export` downloads the batch as JSON or CSV.
///
/// Files are uploaded one request at a time, so the size limit applies to
/// each and a large batch is never in memory all at once.
struct BatchesController: Sendable {
    let context: ServerContext

    func register(on routes: any RoutesBuilder) {
        let maxSize = ByteCount(value: context.configuration.maxUploadBytes)
        routes.post("batches", use: create)
        routes.get("batches", use: list)
        routes.get("batches", ":id", use: show)
        routes.on(.POST, "batches", ":id", "files", body: .collect(maxSize: maxSize), use: addFile)
        routes.get("batches", ":id", "files", ":fileID", "report", use: report)
        routes.put("batches", ":id", "files", ":fileID", "review", use: review)
        routes.get("batches", ":id", "export", use: export)
    }

    @Sendable
    func create(_ request: Request) async throws -> Response {
        let batch = try await Self.reportingErrors { try await context.batches.createBatch() }
        let response = Response(status: .created)
        response.headers.replaceOrAdd(name: .location, value: "/batches/\(batch.id.uuidString.lowercased())")
        try response.content.encode(self.response(for: batch, query: BatchQuery()))
        return response
    }

    @Sendable
    func list(_ request: Request) async throws -> BatchListResponse {
        BatchListResponse(batches: await context.batches.allBatches().map { BatchOverviewResponse($0, timeToLive: timeToLive) })
    }

    @Sendable
    func show(_ request: Request) async throws -> BatchResponse {
        response(for: try await batch(for: request), query: try Self.query(of: request))
    }

    @Sendable
    func addFile(_ request: Request) async throws -> Response {
        let batchID = try Self.batchID(of: request)
        let upload = try AnalyzeController.decodeUpload(request, maxBytes: context.configuration.maxUploadBytes)
        let file = try await Self.reportingErrors {
            try await context.addToBatch(batchID, name: upload.filename, bytes: Data(buffer: upload.data))
        }
        let response = Response(status: .accepted)
        try response.content.encode(BatchFileResponse(file, review: .none))
        return response
    }

    /// A file's report, exactly as `GET /jobs/{id}/report` returns it, but
    /// for as long as the batch exists rather than the job.
    @Sendable
    func report(_ request: Request) async throws -> Response {
        let file = try await file(for: request, in: batch(for: request))
        if let failure = file.failure {
            throw APIError(status: .conflict, code: "job_failed", message: "the file has no report: \(failure.message)")
        }
        guard file.status.isFinished else {
            throw APIError(status: .conflict, code: "job_not_finished", message: "the file is still \(file.status.rawValue)")
        }
        guard let kind = file.kind.flatMap({ MediaKind(rawValue: $0.rawValue) }), let report = try await context.batches.report(for: file.id) else {
            throw APIError(status: .notFound, code: "file_not_found", message: "the file's report is no longer there")
        }
        return AnalyzeController.reportResponse(report, kind: kind)
    }

    /// The body of `PUT /batches/{id}/files/{fileID}/review`.
    struct ReviewForm: Content {
        var status: ReviewStatus
        var note: String?
    }

    @Sendable
    func review(_ request: Request) async throws -> ReviewResponse {
        let batch = try await batch(for: request)
        let file = try file(for: request, in: batch)
        // Only JSON: an HTML form can't send it, so it's one more thing
        // another website would have to get past.
        guard request.headers.contentType?.serialize().hasPrefix("application/json") == true, let form = try? request.content.decode(ReviewForm.self) else {
            let statuses = ReviewStatus.allCases.map(\.rawValue).joined(separator: ", ")
            throw APIError.badRequest("expected JSON with a status (\(statuses)) and an optional note")
        }
        return ReviewResponse(review: try await Self.reportingErrors {
            try await context.batches.review(file.id, in: batch.id, status: form.status, note: form.note ?? "")
        })
    }

    /// The batch with every review and note, as a download. It takes the
    /// same sorting and filtering as `GET /batches/{id}`, but sorts by name
    /// unless asked otherwise.
    @Sendable
    func export(_ request: Request) async throws -> Response {
        let batch = try await batch(for: request)
        var query = try Self.query(of: request)
        if request.query[String.self, at: "sort"] == nil, request.query[String.self, at: "order"] == nil {
            query.sort = .name
            query.order = .ascending
        }
        let files = query.apply(to: batch)

        let body: Data
        let type: HTTPMediaType
        let format = request.query[String.self, at: "format"] ?? "json"
        switch format {
        case "csv":
            body = Data(batch.csv(files: files).utf8)
            type = HTTPMediaType(type: "text", subType: "csv", parameters: ["charset": "utf-8"])
        case "json":
            var reports: [UUID: Data] = [:]
            for file in files where file.status == .complete {
                reports[file.id] = try await context.batches.report(for: file.id)
            }
            body = try BatchExport(batch, files: files, reports: reports, at: Date()).encoded()
            type = .json
        default:
            throw APIError.badRequest("format must be json or csv")
        }

        var headers = HTTPHeaders()
        headers.contentType = type
        // The name is the server's own, never one of the files'.
        headers.add(name: .contentDisposition, value: "attachment; filename=\"forensiclens-batch-\(batch.id.uuidString.lowercased().prefix(8)).\(format)\"")
        return Response(status: .ok, headers: headers, body: .init(data: body))
    }

    // MARK: - Helpers

    private var timeToLive: TimeInterval? {
        context.batches.keepsBatches ? nil : context.configuration.reportTTL
    }

    private func response(for batch: ReviewBatch, query: BatchQuery) -> BatchResponse {
        BatchResponse(
            batch: BatchOverviewResponse(batch, timeToLive: timeToLive),
            limits: .init(maxFiles: context.configuration.maxBatchFiles, maxUploadBytes: context.configuration.maxUploadBytes),
            detectors: batch.detectors.map { .init(id: $0.id, name: $0.name) },
            files: query.apply(to: batch).map { BatchFileResponse($0, review: batch.review(of: $0.id)) }
        )
    }

    /// The batch named in the path, or a 404.
    private func batch(for request: Request) async throws -> ReviewBatch {
        let id = try Self.batchID(of: request)
        return try await Self.reportingErrors { try await context.batches.batch(id) }
    }

    /// The file named in the path, or a 404.
    private func file(for request: Request, in batch: ReviewBatch) throws -> BatchFile {
        let text = request.parameters.get("fileID") ?? ""
        guard let id = UUID(uuidString: text), let file = batch.file(id) else {
            throw APIError(status: .notFound, code: "file_not_found", message: "no file \"\(text)\" in this batch")
        }
        return file
    }

    private static func batchID(of request: Request) throws -> UUID {
        let text = request.parameters.get("id") ?? ""
        guard let id = UUID(uuidString: text) else {
            throw APIError(status: .notFound, code: "batch_not_found", message: "\"\(text)\" isn't a batch id")
        }
        return id
    }

    private static func query(of request: Request) throws -> BatchQuery {
        do {
            return try BatchQuery(parameters: { request.query[String.self, at: $0] })
        } catch let error as BatchQueryError {
            throw APIError.badRequest(error.description)
        }
    }

    /// Runs `body`, turning what the batch store throws into API errors.
    private static func reportingErrors<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as BatchReviewError {
            switch error {
            case .unknownBatch: throw APIError(status: .notFound, code: "batch_not_found", message: error.description)
            case .unknownFile: throw APIError(status: .notFound, code: "file_not_found", message: error.description)
            case .batchFull: throw APIError(status: .conflict, code: "batch_full", message: error.description)
            case .noteTooLong: throw APIError.badRequest(error.description)
            }
        } catch let error as PersistenceError {
            throw APIError(status: .internalServerError, code: "persistence_failed", message: error.description)
        }
    }
}
