import Foundation

/// Reading and writing key files.
public enum KeyFiles {
    /// Writes a new keypair to `<prefix>.key` (private) and `<prefix>.pub`
    /// (public). The private key file is readable and writable by its owner
    /// only (mode 600 where the file system has POSIX permissions).
    ///
    /// - Returns: The paths written and the new public key.
    /// - Throws: `SigningError.fileUnwritable` if either file already exists
    ///   -- an existing key is never overwritten -- or can't be written.
    @discardableResult
    public static func generate(prefix: String) throws -> (privateKeyPath: String, publicKeyPath: String, publicKey: SigningPublicKey) {
        let privatePath = prefix + ".key"
        let publicPath = prefix + ".pub"
        for path in [privatePath, publicPath] where FileManager.default.fileExists(atPath: path) {
            throw SigningError.fileUnwritable(path: path, reason: "the file already exists; ForensicLens never overwrites a key")
        }
        let key = SigningPrivateKey.generate()
        try write(key.armored, to: privatePath, privateFile: true)
        try write(key.publicKey.armored, to: publicPath, privateFile: false)
        return (privatePath, publicPath, key.publicKey)
    }

    /// The private key in the file at `path`.
    public static func privateKey(at path: String) throws -> SigningPrivateKey {
        try SigningPrivateKey(armored: read(path), source: path)
    }

    /// The public key in the file at `path`.
    public static func publicKey(at path: String) throws -> SigningPublicKey {
        try SigningPublicKey(armored: read(path), source: path)
    }

    static func read(_ path: String) throws -> String {
        guard FileManager.default.fileExists(atPath: path) else {
            throw SigningError.fileUnreadable(path: path, reason: "no such file")
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw SigningError.fileUnreadable(path: path, reason: "permission denied")
        }
        guard data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw SigningError.malformedKey(path: path, reason: "it isn't a small text file")
        }
        return text
    }

    static func write(_ text: String, to path: String, privateFile: Bool) throws {
        // Create the file with restricted permissions up front, so a private
        // key never exists on disk readable by others, even briefly.
        let attributes: [FileAttributeKey: Any]? = privateFile ? [.posixPermissions: 0o600] : nil
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: attributes) else {
            throw SigningError.fileUnwritable(path: path, reason: "the file couldn't be created")
        }
    }
}
