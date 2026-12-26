import Foundation

/// Everything the server is configured with, from its command-line options
/// and `FORENSICLENS_*` environment variables (an option wins over its
/// variable). See `ServerConfiguration.usage` for the list.
public struct ServerConfiguration: Sendable, Equatable {
    /// The address to listen on. Loopback by default, so the server is
    /// reachable from this machine only until it's deliberately exposed.
    public var host: String = "127.0.0.1"
    public var port: Int = 8080

    /// When set, every request except `GET /health` must carry this value
    /// in its `X-API-Key` header.
    public var apiKey: String?

    /// How many asynchronous jobs are analyzed at once.
    public var workers: Int = 2
    /// How many asynchronous jobs may wait for a worker before new ones are
    /// refused with 503.
    public var queueCapacity: Int = 16
    /// How long a finished job's status and report stay available, in seconds.
    public var reportTTL: TimeInterval = 900
    /// The largest upload accepted, in bytes. Uploads are held in memory
    /// while they're received.
    public var maxUploadBytes: Int = 256 * 1024 * 1024
    /// The most files one batch of the review dashboard may have.
    public var maxBatchFiles: Int = 50

    /// Where uploads are written while they're analyzed. A fresh
    /// directory under the system's temporary directory when not set.
    public var workDirectory: String?
    /// When set, each upload and its report are also kept here, and never
    /// deleted by the server. Off by default: nothing is retained.
    public var persistDirectory: String?

    /// The analysis config file, as for the CLI. A missing file means the
    /// defaults.
    public var configPath: String = "forensiclens.yaml"

    /// The plugins directory to load detectors from. Plugins are native
    /// code, so the server loads none unless it's told where they are; the
    /// CLI's default locations (and `FORENSICLENS_PLUGINS`) aren't used.
    public var pluginsDirectory: String?

    public init() {}

    /// What the command line asked for.
    public enum Invocation: Equatable {
        case run(ServerConfiguration)
        case help
    }

    /// Reads the configuration from `environment` and then `arguments`
    /// (without the executable's name).
    ///
    /// - Throws: `ServerConfigurationError` for an unknown option, a
    ///   missing or invalid value, or an unreadable API key file.
    public static func parse(arguments: [String], environment: [String: String]) throws -> Invocation {
        var configuration = ServerConfiguration()
        var values: [String: String] = [:]
        for option in options {
            if let value = environment[option.variable], !value.isEmpty {
                values[option.name] = value
            }
        }

        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            if argument == "--help" || argument == "-h" {
                return .help
            }
            var name = argument
            var inlineValue: String?
            if let equals = argument.firstIndex(of: "=") {
                name = String(argument[..<equals])
                inlineValue = String(argument[argument.index(after: equals)...])
            }
            guard options.contains(where: { $0.name == name }) else {
                throw ServerConfigurationError.unknownOption(argument)
            }
            if let inlineValue {
                values[name] = inlineValue
            } else if index < arguments.endIndex, !arguments[index].hasPrefix("--") {
                values[name] = arguments[index]
                index += 1
            } else {
                throw ServerConfigurationError.missingValue(name)
            }
        }

        if let host = values["--host"] {
            configuration.host = host
        }
        if let port = values["--port"] {
            configuration.port = try integer(port, for: "--port", in: 1...65_535)
        }
        if let workers = values["--workers"] {
            configuration.workers = try integer(workers, for: "--workers", in: 1...256)
        }
        if let capacity = values["--queue-capacity"] {
            configuration.queueCapacity = try integer(capacity, for: "--queue-capacity", in: 0...100_000)
        }
        if let ttl = values["--report-ttl"] {
            configuration.reportTTL = TimeInterval(try integer(ttl, for: "--report-ttl", in: 1...31_536_000))
        }
        if let size = values["--max-upload-mb"] {
            configuration.maxUploadBytes = try integer(size, for: "--max-upload-mb", in: 1...16_384) * 1024 * 1024
        }
        if let files = values["--max-batch-files"] {
            configuration.maxBatchFiles = try integer(files, for: "--max-batch-files", in: 1...1000)
        }
        configuration.workDirectory = values["--work-dir"]
        configuration.persistDirectory = values["--persist-dir"]
        configuration.pluginsDirectory = values["--plugins"]
        if let configPath = values["--config"] {
            configuration.configPath = configPath
        }
        if let keyFile = values["--api-key-file"] {
            configuration.apiKey = try readAPIKey(from: keyFile)
        } else if let key = environment["FORENSICLENS_API_KEY"], !key.isEmpty {
            configuration.apiKey = key
        }
        return .run(configuration)
    }

    private struct Option {
        let name: String
        let variable: String
        let help: String
    }

    private static let options: [Option] = [
        Option(name: "--host", variable: "FORENSICLENS_HOST", help: "Address to listen on (default 127.0.0.1: this machine only)."),
        Option(name: "--port", variable: "FORENSICLENS_PORT", help: "Port to listen on (default 8080)."),
        Option(name: "--api-key-file", variable: "FORENSICLENS_API_KEY_FILE", help: "File holding the API key every request must send in X-API-Key. FORENSICLENS_API_KEY sets the key directly."),
        Option(name: "--workers", variable: "FORENSICLENS_WORKERS", help: "Asynchronous jobs analyzed at once (default 2)."),
        Option(name: "--queue-capacity", variable: "FORENSICLENS_QUEUE_CAPACITY", help: "Asynchronous jobs that may wait for a worker before new ones get 503 (default 16)."),
        Option(name: "--report-ttl", variable: "FORENSICLENS_REPORT_TTL", help: "Seconds a finished job's status and report stay available (default 900)."),
        Option(name: "--max-upload-mb", variable: "FORENSICLENS_MAX_UPLOAD_MB", help: "Largest accepted upload, in MiB (default 256)."),
        Option(name: "--max-batch-files", variable: "FORENSICLENS_MAX_BATCH_FILES", help: "Most files in one review batch (default 50)."),
        Option(name: "--work-dir", variable: "FORENSICLENS_WORK_DIR", help: "Where uploads are kept while analyzed (default: a new temporary directory)."),
        Option(name: "--persist-dir", variable: "FORENSICLENS_PERSIST_DIR", help: "Also keep every upload and report here, never deleted (default: off, nothing is retained)."),
        Option(name: "--config", variable: "FORENSICLENS_CONFIG", help: "Analysis config file (default forensiclens.yaml; defaults if missing)."),
        Option(name: "--plugins", variable: "FORENSICLENS_SERVER_PLUGINS", help: "Load third-party detectors from this directory (default: off). Install only plugins you trust."),
    ]

    /// The `--help` text.
    public static var usage: String {
        var text = """
        forensiclens-server -- the ForensicLens analysis pipeline over HTTP

        Usage: forensiclens-server [options]

        Options (each also read from the environment variable shown):

        """
        for option in options {
            text += "  \(option.name) <value>  [\(option.variable)]\n      \(option.help)\n"
        }
        text += """

        Not a hardened internet-facing service: there's no TLS and no rate
        limiting. Put anything reachable beyond this machine behind your own
        reverse proxy and access control. See README.md, "REST API & Docker".
        """
        return text
    }

    private static func integer(_ text: String, for option: String, in range: ClosedRange<Int>) throws -> Int {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else {
            throw ServerConfigurationError.invalidValue(option, text, "expected a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }

    private static func readAPIKey(from path: String) throws -> String {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ServerConfigurationError.unreadableAPIKeyFile(path)
        }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw ServerConfigurationError.invalidValue("--api-key-file", path, "the file is empty")
        }
        return key
    }
}

/// A command-line option or environment variable the server can't use.
public enum ServerConfigurationError: Error, Equatable, CustomStringConvertible {
    case unknownOption(String)
    case missingValue(String)
    case invalidValue(String, String, String)
    case unreadableAPIKeyFile(String)

    public var description: String {
        switch self {
        case .unknownOption(let option):
            return "unknown option \"\(option)\" (see --help)"
        case .missingValue(let option):
            return "\(option) needs a value"
        case .invalidValue(let option, let value, let reason):
            return "invalid value \"\(value)\" for \(option): \(reason)"
        case .unreadableAPIKeyFile(let path):
            return "can't read the API key file \"\(path)\""
        }
    }
}
