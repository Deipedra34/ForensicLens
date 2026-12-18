import Foundation
import ForensicLens
import Vapor

/// Sets up a Vapor application as the ForensicLens REST API server.
///
/// The executable (`forensiclens-server`) and the tests both go through
/// `configure`, so what's tested is exactly what runs.
public enum ForensicLensServer {
    /// - Parameter environment: Where the video and audio analyzers look
    ///   FFmpeg up (`FORENSICLENS_FFMPEG_PATH` and `PATH`).
    public static func configure(_ app: Application, configuration: ServerConfiguration,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        app.http.server.configuration.hostname = configuration.host
        app.http.server.configuration.port = configuration.port

        // Only the server's own error middleware: every error response,
        // Vapor's included, gets the same JSON shape.
        app.middleware = Middlewares()
        app.middleware.use(APIErrorMiddleware())

        // The health check stays open, so a container healthcheck or load
        // balancer needs no key; it reveals nothing beyond the version.
        app.get("health") { _ async -> HealthResponse in
            HealthResponse(status: "ok", version: ForensicLensVersion.current)
        }

        let pipeline = try AnalysisPipeline.load(configPath: configuration.configPath, environment: environment)
        let uploads = try UploadStore(parent: configuration.workDirectory)
        let context = try ServerContext(configuration: configuration, pipeline: pipeline, uploads: uploads)

        let api: any RoutesBuilder = configuration.apiKey.map { app.grouped(APIKeyMiddleware(key: $0)) } ?? app
        AnalyzeController(context: context).register(on: api)
        JobsController(context: context).register(on: api)

        app.lifecycle.use(Housekeeping(context: context))
    }
}

/// Runs for as long as the server does: expires finished jobs on a timer,
/// and on shutdown deletes the upload directory with anything still in it
/// (uploads of jobs that were queued or running).
final class Housekeeping: LifecycleHandler, @unchecked Sendable {
    let context: ServerContext
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    init(context: ServerContext) {
        self.context = context
    }

    func didBootAsync(_ application: Application) async throws {
        let context = context
        let interval = UInt64(context.purgeInterval * 1_000_000_000)
        let task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                await context.purgeExpiredJobs()
            }
        }
        lock.withLock { self.task = task }
    }

    func shutdownAsync(_ application: Application) async {
        let task = lock.withLock {
            defer { self.task = nil }
            return self.task
        }
        task?.cancel()
        context.uploads.removeAll()
    }
}

/// The body of `GET /health`.
struct HealthResponse: Content {
    var status: String
    var version: String
}
