import ForensicLensServer
import Foundation
import Vapor

/// `forensiclens-server`: runs the ForensicLens REST API server.
@main
enum Entrypoint {
    static func main() async throws {
        let configuration: ServerConfiguration
        do {
            switch try ServerConfiguration.parse(arguments: Array(CommandLine.arguments.dropFirst()),
                                                 environment: ProcessInfo.processInfo.environment) {
            case .help:
                print(ServerConfiguration.usage)
                return
            case .run(let parsed):
                configuration = parsed
            }
        } catch {
            FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
            exit(1)
        }

        // Vapor's own command-line handling isn't used: the server's
        // options are its own, and Vapor is only ever asked to `serve`.
        var environment = Environment.production
        environment.arguments = [CommandLine.arguments.first ?? "forensiclens-server", "serve"]
        try LoggingSystem.bootstrap(from: &environment)

        let app = try await Application.make(environment)
        do {
            try await ForensicLensServer.configure(app, configuration: configuration)
            try await app.execute()
        } catch {
            app.logger.report(error: error)
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}
