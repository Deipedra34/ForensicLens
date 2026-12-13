import Foundation

/// Where a single file's report goes: standard output, as always, or the
/// file given with `--output` (which is what a signed report needs, since
/// signing hashes the report file as it is on disk).
struct ReportOutput {
    /// The `--output` file, or `nil` for standard output.
    let path: String?

    static func parse(_ parsed: CLI.ParsedArguments) throws -> ReportOutput {
        ReportOutput(path: try CLI.pathOption("--output", in: parsed))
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
        if let data = "Report written to \(path)\n".data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
