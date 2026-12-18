import Foundation

/// Keeps each analyzed upload and its report in a directory, when the
/// server was started with `--persist-dir`. Without it nothing is kept:
/// uploads are deleted as soon as they're analyzed and reports expire with
/// their jobs.
///
/// Each analysis gets `<directory>/<id>/`, holding `upload` (with the
/// upload's extension, if it had a safe one) and `report.json`. The server
/// never deletes anything here; retention is up to whoever asked for it.
struct ReportPersistence: Sendable {
    let directory: URL

    init(directory: String) throws {
        self.directory = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// Copies the upload and writes the report under `id`.
    func save(id: UUID, upload: URL, report: Data) throws {
        let folder = directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var uploadName = "upload"
        if !upload.pathExtension.isEmpty {
            uploadName += ".\(upload.pathExtension)"
        }
        try FileManager.default.copyItem(at: upload, to: folder.appendingPathComponent(uploadName))
        try report.write(to: folder.appendingPathComponent("report.json"), options: .atomic)
    }
}

/// Keeping a report failed although `--persist-dir` asked for it.
struct PersistenceError: Error, CustomStringConvertible {
    let underlying: any Error

    var description: String {
        "the report couldn't be kept in the persistence directory: \(underlying)"
    }
}
