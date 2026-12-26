import BatchReview
import Foundation
import Vapor

/// The review dashboard's API:
///
/// - `POST /batches` starts a batch, `GET /batches` lists them.
/// - `POST /batches/{id}/files` adds one file and queues its analysis.
/// - `GET /batches/{id}` returns the files, sorted and filtered.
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
