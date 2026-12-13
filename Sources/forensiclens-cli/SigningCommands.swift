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

    /// The exit status of a verification that ran and failed, kept apart
    /// from 1 (a usage error or an unreadable file) so scripts can tell
    /// "this report doesn't verify" from "this couldn't be checked".
    static let verificationFailedExitCode: Int32 = 3

    /// `forensiclens-cli verify-report <report> --public-key <file>
    /// [--input <analyzed file>] [--record <file>] [--signature <file>]`.
    static func verifyReport(_ parsed: CLI.ParsedArguments) -> Int32 {
        guard let report = parsed.positionals.first else {
            printError("missing <report>, e.g. forensiclens-cli verify-report photo-report.txt --public-key custody.pub")
            return 1
        }
        do {
            guard let keyPath = try CLI.pathOption("--public-key", in: parsed) else {
                printError("verify-report needs --public-key <file>: the public key of whoever signed the report")
                return 1
            }
            let key = try KeyFiles.publicKey(at: keyPath)
            let input = try CLI.pathOption("--input", in: parsed)
            let result = try ReportVerifier.verify(report: report, publicKey: key,
                                                   recordPath: try CLI.pathOption("--record", in: parsed),
                                                   signaturePath: try CLI.pathOption("--signature", in: parsed),
                                                   input: input)
            print(render(result, inputChecked: input != nil))
            return result.isValid ? 0 : verificationFailedExitCode
        } catch {
            printError("\(error)")
            return 1
        }
    }

    /// The verdict, every check, and what the signed record says.
    static func render(_ result: VerificationReport, inputChecked: Bool) -> String {
        var lines = [headline(result.status)]
        lines += result.checks.map { "  [\($0.passed ? "ok" : "FAIL")] \($0.description)" }
        if let record = result.record {
            lines.append("")
            lines.append("Signed record: \(record.tool.name) \(record.tool.version), \(record.createdAt) by the \(record.clock).")
            lines.append("Analysis: \(record.analysis.kind) \"\(record.analysis.command)\" of \(record.input.name) (SHA-256 \(record.input.sha256)), detectors: \(record.analysis.detectors.joined(separator: ", ")).")
            if !inputChecked {
                lines.append("The analyzed file itself wasn't checked; add --input <file> to confirm it's the one in the record.")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func headline(_ status: VerificationReport.Status) -> String {
        switch status {
        case .valid:
            return "PASSED: the report is exactly as it was when it was signed with this key."
        case .wrongKey:
            return "FAILED (wrong key): the report was signed with a different key than the one given."
        case .recordModified:
            return "FAILED (custody record altered): the signed record was edited after it was signed."
        case .invalidSignature:
            return "FAILED (invalid signature): the signature doesn't match the record; the signature file was tampered with or corrupted."
        case .reportModified:
            return "FAILED (hash mismatch): the report was modified after it was signed."
        case .reportMissing:
            return "FAILED (report missing): a report named in the record can't be found."
        case .inputMismatch:
            return "FAILED (input mismatch): the file given is not the one that was analyzed."
        case .timestampInvalid:
            return "FAILED (timestamp invalid): the trusted timestamp is missing or covers a different signature."
        }
    }

    static func printError(_ message: String) {
        guard let data = ("Error: " + message + "\n").data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }
}
