import Foundation
import ReportSigning

/// The CLI's report-signing commands: `generate-keypair` and
/// `verify-report`. The cryptography and file formats live in
/// `ReportSigning`; this only parses arguments and prints results.
enum SigningCommands {
    /// `forensiclens-cli generate-keypair <path-prefix>`: writes
    /// `<prefix>.key` (private, owner-only) and `<prefix>.pub` (public).
    static func generateKeypair(_ parsed: CLI.ParsedArguments) -> Int32 {
        guard let prefix = parsed.positionals.first, !prefix.isEmpty else {
            printError("missing <path-prefix>, e.g. forensiclens-cli generate-keypair ~/.forensiclens/custody")
            return 1
        }
        do {
            let written = try KeyFiles.generate(prefix: prefix)
            print("""
            Private key: \(written.privateKeyPath)
            Public key:  \(written.publicKeyPath)
            Fingerprint: \(written.publicKey.fingerprint)

            Sign reports with --sign-with \(written.privateKeyPath), and give the public key to
            whoever needs to verify them. Keep the private key secret: anyone who has it can sign
            reports as you. Don't commit it, email it, or put it in shared or synced folders; keep a
            backup somewhere offline. If it leaks, stop using it, generate a new pair, and tell
            everyone who trusts the old public key.
            """)
            return 0
        } catch {
            printError("\(error)")
            return 1
        }
    }

    static func printError(_ message: String) {
        guard let data = ("Error: " + message + "\n").data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }
}
