import BatchReview
import Foundation

/// Keeps review batches in the persistence directory, next to the reports
/// kept there: `<directory>/batches/<batch id>.json` for each batch, whose
/// files' reports are in `<directory>/<file id>/report.json`.
struct BatchPersistence: BatchStorage {
    let directory: URL
    let reports: ReportPersistence

    init(reports: ReportPersistence) throws {
        self.reports = reports
        directory = reports.directory.appendingPathComponent("batches", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func save(_ batch: ReviewBatch) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(batch).write(to: directory.appendingPathComponent("\(batch.id.uuidString.lowercased()).json"), options: .atomic)
        } catch {
            throw PersistenceError(underlying: error)
        }
    }

    /// - Throws: A `BatchPersistenceError` naming the file that can't be
    ///   read, rather than starting without it as if it had never existed.
    func loadBatches() throws -> [ReviewBatch] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { file in
                do {
                    return try decoder.decode(ReviewBatch.self, from: Data(contentsOf: file))
                } catch {
                    throw BatchPersistenceError(file: file.path, underlying: error)
                }
            }
    }

    func report(for file: UUID) throws -> Data? {
        let url = reports.directory.appendingPathComponent(file.uuidString.lowercased(), isDirectory: true).appendingPathComponent("report.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }
}

/// A kept batch that can't be read back.
struct BatchPersistenceError: Error, CustomStringConvertible {
    let file: String
    let underlying: any Error

    var description: String {
        "the kept batch \(file) can't be read (move it away to start without it): \(underlying)"
    }
}
