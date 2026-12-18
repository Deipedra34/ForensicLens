import Foundation
import ForensicLens
import Vapor

/// Sets up a Vapor application as the ForensicLens REST API server.
///
/// The executable (`forensiclens-server`) and the tests both go through
/// `configure`, so what's tested is exactly what runs.
public enum ForensicLensServer {
    public static func configure(_ app: Application, configuration: ServerConfiguration) async throws {
        app.http.server.configuration.hostname = configuration.host
        app.http.server.configuration.port = configuration.port

        // Only the server's own error middleware: every error response,
        // Vapor's included, gets the same JSON shape.
        app.middleware = Middlewares()
        app.middleware.use(APIErrorMiddleware())

        app.get("health") { _ async -> HealthResponse in
            HealthResponse(status: "ok", version: ForensicLensVersion.current)
        }
    }
}

/// The body of `GET /health`.
struct HealthResponse: Content {
    var status: String
    var version: String
}
