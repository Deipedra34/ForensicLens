import Foundation

/// Where uploads live while they're analyzed: a directory of the server's
/// own, readable by its owner only, holding each upload under a random
/// name. The client's filename is never used as a path; only its extension
/// is kept (letters and digits, at most 10), since the CLI's format
/// detection falls back to it for a damaged video header.
///
/// Uploads are removed as soon as their analysis ends, and the whole
/// directory when the server shuts down.
final class UploadStore: Sendable {
    let directory: URL

    /// Creates a new directory for this server run inside `parent` (the
    /// system's temporary directory when `nil`).
    init(parent: String?) throws {
        let base = parent.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        directory = base.appendingPathComponent("forensiclens-server-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// Writes an upload and returns where it is.
    func store(_ bytes: Data, originalFilename: String?) throws -> URL {
        var name = UUID().uuidString
        if let fileExtension = Self.safeExtension(of: originalFilename) {
            name += ".\(fileExtension)"
        }
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }

    /// Deletes one upload; a file that's already gone is fine.
    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes the directory and everything left in it.
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The filename's extension, lowercased, if it's 1 to 10 ASCII letters
    /// and digits; `nil` otherwise.
    static func safeExtension(of filename: String?) -> String? {
        guard let filename, let dot = filename.lastIndex(of: ".") else { return nil }
        let candidate = filename[filename.index(after: dot)...].lowercased()
        guard (1...10).contains(candidate.count),
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return candidate
    }
}
