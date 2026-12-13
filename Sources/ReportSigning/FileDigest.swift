import Foundation
import Crypto

/// SHA-256 digests of files and data, as lowercase hex.
///
/// SHA-256 comes from swift-crypto; nothing here implements a hash. Files
/// are read in fixed-size chunks, so hashing a multi-gigabyte video takes
/// constant memory.
public enum FileDigest {
    /// Bytes read per chunk when hashing a file.
    static let chunkSize = 1 << 20

    /// The SHA-256 of `data`.
    public static func sha256(of data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    /// The SHA-256 of `data`, as its 32 raw bytes.
    public static func sha256Bytes(of data: Data) -> [UInt8] {
        Array(SHA256.hash(data: data))
    }

    /// The SHA-256 of the file at `path`, and its size in bytes.
    ///
    /// - Throws: `SigningError.fileUnreadable` if the file doesn't exist or
    ///   can't be read.
    public static func sha256(ofFileAt path: String) throws -> (digest: String, size: Int) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw SigningError.fileUnreadable(path: path, reason: "no such file")
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw SigningError.fileUnreadable(path: path, reason: "permission denied")
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        var size = 0
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw SigningError.fileUnreadable(path: path, reason: error.localizedDescription)
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            size += chunk.count
        }
        return (hex(hasher.finalize()), size)
    }

    /// Lowercase hex of a digest's bytes.
    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        let digits = Array("0123456789abcdef")
        var result = ""
        for byte in bytes {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 0x0F)])
        }
        return result
    }
}
