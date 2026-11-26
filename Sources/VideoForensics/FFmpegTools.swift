import Foundation

/// The `ffmpeg` and `ffprobe` executables video analysis runs.
///
/// FFmpeg is used as two command-line tools in separate processes, not as
/// linked libraries: `ffprobe` reads the container, stream, and packet
/// metadata, and `ffmpeg` decodes the sampled frames to raw RGB on a pipe.
/// That keeps the package free of any build-time dependency on FFmpeg's C
/// libraries (and of their ABI, which changes between major versions), and
/// it means FFmpeg's license -- LGPL or GPL, depending on how a given build
/// was configured -- applies to the FFmpeg the user installed, not to this
/// package, which neither links nor redistributes it. See README.md, "Video
/// Forensics".
///
/// The tools are found, in order, at:
/// 1. an explicit path: the `video.ffmpegPath` config setting or the
///    `FORENSICLENS_FFMPEG_PATH` environment variable for `ffmpeg` (either
///    the executable or the directory holding it), and
///    `FORENSICLENS_FFPROBE_PATH` for `ffprobe` (otherwise the `ffprobe`
///    next to the chosen `ffmpeg`);
/// 2. the directories on `PATH`;
/// 3. the usual install locations: `/opt/homebrew/bin` (Homebrew on Apple
///    silicon), `/usr/local/bin` (Homebrew on Intel, source builds),
///    `/usr/bin` (Linux distribution packages), and `/snap/bin`.
public struct FFmpegTools: Sendable, Equatable {
    public let ffmpeg: URL
    public let ffprobe: URL

    public init(ffmpeg: URL, ffprobe: URL) {
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    public static let ffmpegEnvironmentKey = "FORENSICLENS_FFMPEG_PATH"
    public static let ffprobeEnvironmentKey = "FORENSICLENS_FFPROBE_PATH"

    /// Searched after `PATH`.
    static let fallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/snap/bin"]

    /// Finds both tools.
    ///
    /// - Parameter configuredPath: `video.ffmpegPath` from the config, which
    ///   takes precedence over `FORENSICLENS_FFMPEG_PATH`.
    /// - Throws: `VideoForensicsError.ffmpegUnavailable` naming what was
    ///   searched. An explicit path that doesn't hold the tool is an error
    ///   rather than silently falling back to another copy.
    public static func locate(configuredPath: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> FFmpegTools {
        let ffmpegSource: (path: String, origin: String)?
        if let configuredPath, !configuredPath.isEmpty {
            ffmpegSource = (configuredPath, "video.ffmpegPath")
        } else if let fromEnvironment = environment[ffmpegEnvironmentKey], !fromEnvironment.isEmpty {
            ffmpegSource = (fromEnvironment, ffmpegEnvironmentKey)
        } else {
            ffmpegSource = nil
        }
        let ffmpeg = try find("ffmpeg", explicit: ffmpegSource, environment: environment)

        let ffprobeSource: (path: String, origin: String)?
        if let fromEnvironment = environment[ffprobeEnvironmentKey], !fromEnvironment.isEmpty {
            ffprobeSource = (fromEnvironment, ffprobeEnvironmentKey)
        } else if ffmpegSource != nil {
            // An explicitly chosen ffmpeg brings its own ffprobe.
            ffprobeSource = (ffmpeg.deletingLastPathComponent().path, "the directory of the chosen ffmpeg")
        } else {
            ffprobeSource = nil
        }
        let ffprobe = try find("ffprobe", explicit: ffprobeSource, environment: environment)
        return FFmpegTools(ffmpeg: ffmpeg, ffprobe: ffprobe)
    }

    static func find(_ tool: String, explicit: (path: String, origin: String)?, environment: [String: String]) throws -> URL {
        let name = executableName(tool)
        if let explicit {
            if isDirectory(explicit.path) {
                let candidate = URL(fileURLWithPath: explicit.path).appendingPathComponent(name)
                if isExecutable(candidate.path) { return candidate }
            } else if isExecutable(explicit.path) {
                return URL(fileURLWithPath: explicit.path)
            }
            throw VideoForensicsError.ffmpegUnavailable("\(explicit.origin) points at \(explicit.path), which is not the \(tool) executable or a directory containing it")
        }

        let separator: Character
        #if os(Windows)
        separator = ";"
        #else
        separator = ":"
        #endif
        let pathDirectories = (environment["PATH"] ?? "").split(separator: separator).map(String.init)
        for directory in pathDirectories + fallbackDirectories where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if isExecutable(candidate.path) { return candidate }
        }
        throw VideoForensicsError.ffmpegUnavailable("\(tool) was not found on PATH or in \(fallbackDirectories.joined(separator: ", "))")
    }

    static func executableName(_ tool: String) -> String {
        #if os(Windows)
        return tool + ".exe"
        #else
        return tool
        #endif
    }

    static func isExecutable(_ path: String) -> Bool {
        !isDirectory(path) && FileManager.default.isExecutableFile(atPath: path)
    }

    static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    // MARK: - Version

    /// The first line of `ffmpeg -version`, e.g. "ffmpeg version 6.1.1", or
    /// `nil` if it can't be run. Recorded in video reports so a result can
    /// be reproduced with the same decoder.
    public func versionLine() -> String? {
        guard let result = try? FFmpegTools.run(ffmpeg, arguments: ["-hide_banner", "-version"]), result.status == 0 else { return nil }
        let text = String(decoding: result.stdout, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).first.map { line in
            // Drop the copyright notice that follows the version.
            let trimmed = String(line)
            if let range = trimmed.range(of: " Copyright") { return String(trimmed[..<range.lowerBound]) }
            return trimmed
        }
    }

    /// The major version number in an `ffmpeg -version` line: 6 for
    /// "ffmpeg version 6.1.1-3ubuntu5", 7 for "ffmpeg version n7.0.2", `nil`
    /// for a build from git ("ffmpeg version N-113444-g...") or anything
    /// unrecognized.
    public static func majorVersion(fromVersionLine line: String) -> Int? {
        guard let range = line.range(of: "version ") else { return nil }
        var token = Substring(line[range.upperBound...].prefix { !$0.isWhitespace })
        if token.first == "n", token.dropFirst().first?.isNumber == true {
            token = token.dropFirst()
        }
        let digits = token.prefix { $0.isNumber }
        return Int(digits)
    }

    // MARK: - Running

    /// A finished process: its exit status, standard output, and the text
    /// it wrote to standard error.
    struct ProcessResult: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: String
    }

    /// Runs `executable` to completion and collects its output.
    static func run(_ executable: URL, arguments: [String]) throws -> ProcessResult {
        var stdout = Data()
        let (status, stderr) = try runStreaming(executable, arguments: arguments) { handle in
            stdout = handle.readDataToEndOfFile()
        }
        return ProcessResult(status: status, stdout: stdout, stderr: stderr)
    }

    /// Runs `executable`, handing its standard output to `consume` as it's
    /// produced, so large outputs (decoded frames) never have to be held in
    /// memory all at once. Standard error is drained on a separate thread
    /// meanwhile, so a chatty process can't block on a full pipe. If
    /// `consume` throws, the process is terminated and the error rethrown.
    ///
    /// - Returns: The exit status and everything written to standard error.
    static func runStreaming(_ executable: URL, arguments: [String], consume: (FileHandle) throws -> Void) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw VideoForensicsError.ffmpegUnavailable("could not start \(executable.path) (\(error.localizedDescription))")
        }

        let collected = CollectedData()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            collected.data = errors.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }

        do {
            try consume(output.fileHandleForReading)
        } catch {
            if process.isRunning { process.terminate() }
            // Unblock a process still writing to a pipe nobody reads.
            _ = output.fileHandleForReading.readDataToEndOfFile()
            drained.wait()
            process.waitUntilExit()
            throw error
        }
        // Read anything `consume` left behind, so the process can exit.
        _ = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        let stderr = String(decoding: collected.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, stderr)
    }

    /// Standard error, written by the draining thread and read only after
    /// it has finished (`DispatchGroup.wait` orders the two).
    private final class CollectedData: @unchecked Sendable {
        var data = Data()
    }
}
