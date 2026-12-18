import Foundation

/// What the route handlers share for one server run.
final class ServerContext: Sendable {
    let configuration: ServerConfiguration
    let pipeline: AnalysisPipeline
    let uploads: UploadStore

    init(configuration: ServerConfiguration, pipeline: AnalysisPipeline, uploads: UploadStore) {
        self.configuration = configuration
        self.pipeline = pipeline
        self.uploads = uploads
    }
}
