import Foundation
import Vapor

/// An error the API reports to the client: an HTTP status, a stable
/// machine-readable `code`, and a message for people.
///
/// Every failure the server knows about is one of these, so a client can
/// branch on `code` instead of parsing messages. The body is always
/// `{"error": {"code": "...", "message": "..."}}` (see openapi.yaml, `Error`).
struct APIError: AbortError, Equatable {
    var status: HTTPResponseStatus
    var code: String
    var message: String
    var headers: HTTPHeaders = [:]

    var reason: String { message }

    static func badRequest(_ message: String) -> APIError {
        APIError(status: .badRequest, code: "bad_request", message: message)
    }

    static let unauthorized = APIError(status: .unauthorized, code: "unauthorized",
                                       message: "a valid API key is required in the X-API-Key header")

    static func unsupportedMediaType(_ message: String) -> APIError {
        APIError(status: .unsupportedMediaType, code: "unsupported_media_type", message: message)
    }

    static func analysisFailed(_ message: String) -> APIError {
        APIError(status: .unprocessableEntity, code: "analysis_failed", message: message)
    }

    static func jobNotFound(_ id: String) -> APIError {
        APIError(status: .notFound, code: "job_not_found",
                 message: "no job \"\(id)\" (it never existed, or its results expired)")
    }
}

/// The JSON body of every error response.
struct ErrorResponse: Content, Equatable {
    struct Detail: Content, Equatable {
        var code: String
        var message: String
    }

    var error: Detail
}

/// Turns every error, from the server's own or from Vapor (an unknown
/// route, an oversized body), into an `ErrorResponse`. Errors the server
/// doesn't recognize become a 500 with a generic message, and are logged,
/// so internal details never reach the client.
struct APIErrorMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            let apiError = Self.apiError(for: error)
            if apiError.status == .internalServerError {
                request.logger.report(error: error)
            }
            let response = Response(status: apiError.status, headers: apiError.headers)
            try response.content.encode(ErrorResponse(error: .init(code: apiError.code, message: apiError.message)))
            return response
        }
    }

    static func apiError(for error: any Error) -> APIError {
        if let apiError = error as? APIError {
            return apiError
        }
        if let abort = error as? any AbortError {
            return APIError(status: abort.status, code: code(for: abort.status), message: abort.reason, headers: abort.headers)
        }
        return APIError(status: .internalServerError, code: "internal_error", message: "the server hit an unexpected error")
    }

    private static func code(for status: HTTPResponseStatus) -> String {
        switch status {
        case .badRequest: return "bad_request"
        case .unauthorized: return "unauthorized"
        case .notFound: return "not_found"
        case .methodNotAllowed: return "method_not_allowed"
        case .payloadTooLarge: return "payload_too_large"
        case .unsupportedMediaType: return "unsupported_media_type"
        case .unprocessableEntity: return "unprocessable"
        case .serviceUnavailable: return "unavailable"
        default: return status.code < 500 ? "client_error" : "internal_error"
        }
    }
}
