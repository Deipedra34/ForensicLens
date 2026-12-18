import Foundation
import Vapor

/// `POST /analyze`: analyzes an uploaded image while the request waits and
/// returns its report.
///
/// The upload is a `multipart/form-data` body with the file in a field
/// named `file`. The response body is the report exactly as
/// `forensiclens-cli report <file> --json` prints it.
struct AnalyzeController: Sendable {
    let context: ServerContext

    func register(on routes: any RoutesBuilder) {
        let maxSize = ByteCount(value: context.configuration.maxUploadBytes)
        routes.on(.POST, "analyze", body: .collect(maxSize: maxSize), use: analyze)
    }

    @Sendable
    func analyze(_ request: Request) async throws -> Response {
        let upload = try Self.decodeUpload(request, maxBytes: context.configuration.maxUploadBytes)
        let url = try context.uploads.store(Data(buffer: upload.data), originalFilename: upload.filename)
        defer { context.uploads.remove(url) }

        let kind = try Self.detectKind(of: url, filename: upload.filename)
        guard kind.isAnalyzedSynchronously else {
            throw APIError(status: .unprocessableEntity, code: "use_async_endpoint",
                           message: "\(kind.rawValue) files are analyzed asynchronously: POST them to /analyze/async and poll the job it returns")
        }
        let pipeline = context.pipeline
        let report: Data
        do {
            report = try await Blocking.run { try pipeline.analyzeImage(at: url) }
        } catch {
            throw APIError.analysisFailed("the image couldn't be analyzed: \(error)")
        }
        let analysisID = UUID()
        do {
            try context.persist(id: analysisID, upload: url, report: report)
        } catch {
            request.logger.report(error: error)
            throw APIError(status: .internalServerError, code: "persistence_failed", message: "\(error)")
        }
        let response = Self.reportResponse(report, kind: kind)
        if context.persistence != nil {
            // Where in the persistence directory this report was kept.
            response.headers.add(name: "X-ForensicLens-Persisted-ID", value: analysisID.uuidString.lowercased())
        }
        return response
    }

    // MARK: - Shared with the asynchronous endpoints

    /// The form an upload arrives in.
    struct UploadForm: Content {
        var file: File
    }

    /// The uploaded file, or a 400 saying what a valid upload looks like
    /// (a 413 when it's over the size limit).
    ///
    /// The route's body limit already stops an oversized upload while it
    /// streams in; this check covers a body that arrived whole.
    static func decodeUpload(_ request: Request, maxBytes: Int) throws -> File {
        if let size = request.body.data?.readableBytes, size > maxBytes {
            throw APIError(status: .payloadTooLarge, code: "payload_too_large",
                           message: "the upload is larger than this server accepts (\(maxBytes) bytes at most)")
        }
        let form: UploadForm
        do {
            form = try request.content.decode(UploadForm.self)
        } catch {
            throw APIError.badRequest("expected a multipart/form-data upload with the file in a field named \"file\"")
        }
        guard form.file.data.readableBytes > 0 else {
            throw APIError.badRequest("the uploaded file is empty")
        }
        return form.file
    }

    /// The upload's kind, or a 415 when it's nothing ForensicLens analyzes.
    static func detectKind(of url: URL, filename: String) throws -> MediaKind {
        guard let kind = MediaKind.detect(fileAt: url.path) else {
            throw APIError.unsupportedMediaType("\"\(filename)\" isn't an image, video, or audio format ForensicLens recognizes (see `forensiclens-cli formats`)")
        }
        return kind
    }

    /// A 200 carrying a report.
    static func reportResponse(_ report: Data, kind: MediaKind) -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .json
        headers.add(name: "X-ForensicLens-Media-Kind", value: kind.rawValue)
        return Response(status: .ok, headers: headers, body: .init(data: report))
    }
}
