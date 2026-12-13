import Foundation
import ForensicLens
import ReportSigning

/// Where a single file's report goes: standard output, as always, or the
/// file given with `--output` (which is what a signed report needs, since
/// signing hashes the report file as it is on disk) -- and, with
/// `--sign-with <keyfile>`, the signed chain-of-custody record next to it.
struct ReportOutput {
    /// The `--output` file, or `nil` for standard output.
    let path: String?
    /// The private key from `--sign-with`, or `nil` for an unsigned report.
    let signingKey: SigningPrivateKey?
    /// The RFC 3161 timestamp authority from `--timestamp-url`, if any.
    let timestampAuthority: TimestampClient?

    /// Reads `--output`, `--sign-with`, and `--timestamp-url`. The key is
    /// loaded here, before any analysis runs, so a missing or malformed key
    /// stops the command with a clear error instead of producing an
    /// unsigned report.
    static func parse(_ parsed: CLI.ParsedArguments) throws -> ReportOutput {
        let path = try CLI.pathOption("--output", in: parsed)
        let timestampURL = try CLI.pathOption("--timestamp-url", in: parsed)
        guard let keyPath = try CLI.pathOption("--sign-with", in: parsed) else {
            guard timestampURL == nil else { throw CLIError.timestampNeedsSigning }
            return ReportOutput(path: path, signingKey: nil, timestampAuthority: nil)
        }
        guard path != nil else { throw CLIError.signingNeedsOutput }
        var authority: TimestampClient?
        if let timestampURL {
            guard let url = URL(string: timestampURL), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
                throw CLIError.invalidTimestampURL(timestampURL)
            }
            authority = TimestampClient(authority: url)
        }
        return ReportOutput(path: path, signingKey: try KeyFiles.privateKey(at: keyPath), timestampAuthority: authority)
    }

    /// Prints `text`, or writes it (with the same trailing newline `print`
    /// adds) to the output file.
    func emit(_ text: String) throws {
        guard let path else {
            print(text)
            return
        }
        do {
            try (text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            throw CLIError.cannotWriteFile(path, "\(error)")
        }
        // stderr, so nothing else ends up mixed into the report.
        note("Report written to \(path)")
    }

    /// Signs the report just written (and the HTML report, if one was), if
    /// `--sign-with` was given: writes `<report>.custody.json` and
    /// `<report>.custody.sig`. Does nothing for an unsigned report.
    func sign(input: String, json: Bool, htmlReport: String?, kind: String, command: String, detectors: [String], configuration: ForensicLensConfig) throws {
        guard let key = signingKey, let path else { return }
        var reports = [ReportSigner.ReportFile(path: path, role: "report", format: json ? "json" : "text")]
        if let htmlReport {
            reports.append(ReportSigner.ReportFile(path: htmlReport, role: "html-report", format: "html"))
        }
        let analysis = CustodyRecord.Analysis(kind: kind, command: command, detectors: detectors, configuration: try JSONValue.encoding(configuration))
        let signed = try ReportSigner(key: key, toolVersion: ForensicLensVersion.current)
            .sign(input: input, reports: reports, analysis: analysis, timestampAuthority: timestampAuthority)
        note("Signed with \(key.publicKey.fingerprint): \(signed.recordPath) and \(signed.signaturePath)")
        if let timestamp = signed.signature.timestamp {
            note("Trusted timestamp from \(timestamp.authority): \(timestamp.tokenFile)")
        }
    }

    private func note(_ message: String) {
        if let data = (message + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
