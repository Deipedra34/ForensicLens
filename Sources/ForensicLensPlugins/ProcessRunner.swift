import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import ForensicLensPluginAPI

/// Calls a plugin in a separate `forensiclens-plugin-host` process, one
/// process per call.
///
/// This is the isolation the platform allows without a sandbox: the plugin's
/// code never runs in ForensicLens's own process, so a plugin that crashes
/// (a bad pointer, a failed precondition, an abort) only ends the helper,
/// and one that hangs is killed at the timeout -- terminated, then killed
/// outright if it doesn't stop. Starting a process per call costs a few
/// milliseconds, small next to any detector worth writing.
///
/// It is not a sandbox: the helper runs as the same user, with the same
/// access to files and the network as ForensicLens itself.
public struct ProcessRunner: PluginRunner {
    public let hostExecutable: URL
    public let library: URL

    public init(hostExecutable: URL, library: URL) {
        self.hostExecutable = hostExecutable
        self.library = library
        Self.ignoreBrokenPipes()
    }

    public func call(_ request: [UInt8], timeout: TimeInterval) -> PluginCallResult {
        let outcome = Self.execute(hostExecutable, arguments: [library.path], input: Data(request), timeout: timeout)
        switch outcome {
        case .timedOut:
            return .timedOut(timeout)
        case .couldNotStart(let reason):
            return .failed(reason)
        case .finished(let status, let signaled, let output, let errors):
            if signaled {
                return .crashed("the plugin crashed (signal \(status))\(errors.isEmpty ? "" : ": \(errors)")")
            }
            if status == 2 {
                return .failed(errors.isEmpty ? "the plugin couldn't be loaded" : errors)
            }
            if status != 0 {
                return .crashed("the plugin's process exited with status \(status)\(errors.isEmpty ? "" : ": \(errors)")")
            }
            do {
                return .response(try PluginWire.decodeResponse([UInt8](output)))
            } catch {
                return .failed("\(error)")
            }
        }
    }

    /// What `library` says it is -- its API version and detectors -- asked
    /// of it in a helper process.
    public static func describe(hostExecutable: URL, library: URL, timeout: TimeInterval) throws -> PluginDescription {
        ignoreBrokenPipes()
        switch execute(hostExecutable, arguments: ["--describe", library.path], input: nil, timeout: timeout) {
        case .timedOut:
            throw PluginLoadError.libraryUnloadable("listing its detectors took longer than \(Int(timeout)) s")
        case .couldNotStart(let reason):
            throw PluginLoadError.hostUnavailable(reason)
        case .finished(let status, let signaled, let output, let errors):
            guard !signaled, status == 0 else {
                let reason = signaled ? "it crashed while loading (signal \(status))" : (errors.isEmpty ? "status \(status)" : errors)
                throw PluginLoadError.libraryUnloadable(reason)
            }
            do {
                return try JSONDecoder().decode(PluginDescription.self, from: output)
            } catch {
                throw PluginLoadError.detectorsMismatch("the library's description isn't readable (\(error))")
            }
        }
    }

    // MARK: - Running the helper

    enum Outcome {
        case finished(status: Int32, signaled: Bool, output: Data, errors: String)
        case timedOut
        case couldNotStart(String)
    }

    /// Runs `executable` with `input` on its standard input, waiting at most
    /// `timeout` seconds for it to exit.
    static func execute(_ executable: URL, arguments: [String], input: Data?, timeout: TimeInterval) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            return .couldNotStart("couldn't start \(executable.path): \(error.localizedDescription)")
        }

        let output = DataBox()
        let errors = DataBox()
        let drained = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        drained.enter()
        queue.async {
            output.data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        drained.enter()
        queue.async {
            errors.data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        if let input {
            let writer = inputPipe.fileHandleForWriting
            queue.async {
                // Fails quietly (EPIPE) if the helper has already died.
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            _ = drained.wait(timeout: .now() + 2)
            return .timedOut
        }
        _ = drained.wait(timeout: .now() + 5)
        let message = String(decoding: errors.data.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return .finished(status: process.terminationStatus, signaled: process.terminationReason == .uncaughtSignal,
                         output: output.data, errors: message)
    }

    /// Writing to a pipe whose reader has died raises SIGPIPE, which ends the
    /// writing process by default; ForensicLens must survive a helper dying
    /// mid-request, so the signal is ignored and the write just fails.
    static func ignoreBrokenPipes() {
        _ = brokenPipesIgnored
    }

    private static let brokenPipesIgnored: Bool = {
        signal(SIGPIPE, SIG_IGN)
        return true
    }()

    final class DataBox: @unchecked Sendable {
        var data = Data()
    }
}

/// Finds the `forensiclens-plugin-host` executable: `FORENSICLENS_PLUGIN_HOST`
/// if set, else next to the running executable (where `swift build` and an
/// install put it, beside `forensiclens-cli`).
public enum PluginHostLocator {
    public static let environmentKey = "FORENSICLENS_PLUGIN_HOST"
    public static let executableName = "forensiclens-plugin-host"

    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return FileManager.default.isExecutableFile(atPath: explicit) ? URL(fileURLWithPath: explicit) : nil
        }
        var candidates: [URL] = []
        if let main = Bundle.main.executableURL {
            candidates.append(main.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(executableName))
        }
        if let first = CommandLine.arguments.first, !first.isEmpty {
            candidates.append(URL(fileURLWithPath: first).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(executableName))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
