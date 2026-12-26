import Foundation
import Testing
@testable import ForensicLensServer

/// The server's options: defaults, environment variables, command-line
/// options winning over them, and clear errors for bad values.
@Suite struct ServerConfigurationTests {
    private func parse(_ arguments: [String], environment: [String: String] = [:]) throws -> ServerConfiguration {
        guard case .run(let configuration) = try ServerConfiguration.parse(arguments: arguments, environment: environment) else {
            throw TestFailure("expected a configuration, got --help")
        }
        return configuration
    }

    @Test func defaultsAreLocalAndRetainNothing() throws {
        let configuration = try parse([])
        #expect(configuration.host == "127.0.0.1")
        #expect(configuration.port == 8080)
        #expect(configuration.apiKey == nil)
        #expect(configuration.workers == 2)
        #expect(configuration.queueCapacity == 16)
        #expect(configuration.reportTTL == 900)
        #expect(configuration.maxUploadBytes == 256 * 1024 * 1024)
        #expect(configuration.workDirectory == nil)
        #expect(configuration.persistDirectory == nil)
        #expect(configuration.configPath == "forensiclens.yaml")
    }

    @Test func optionsAreRead() throws {
        let configuration = try parse(["--host", "0.0.0.0", "--port=9000", "--workers", "4", "--queue-capacity", "0",
                                       "--report-ttl", "60", "--max-upload-mb", "8", "--work-dir", "/tmp/w",
                                       "--persist-dir", "/data", "--config", "custom.yaml"])
        #expect(configuration.host == "0.0.0.0")
        #expect(configuration.port == 9000)
        #expect(configuration.workers == 4)
        #expect(configuration.queueCapacity == 0)
        #expect(configuration.reportTTL == 60)
        #expect(configuration.maxUploadBytes == 8 * 1024 * 1024)
        #expect(configuration.workDirectory == "/tmp/w")
        #expect(configuration.persistDirectory == "/data")
        #expect(configuration.configPath == "custom.yaml")
    }

    @Test func environmentVariablesAreRead() throws {
        let configuration = try parse([], environment: [
            "FORENSICLENS_HOST": "0.0.0.0", "FORENSICLENS_PORT": "8181", "FORENSICLENS_WORKERS": "3",
            "FORENSICLENS_REPORT_TTL": "120", "FORENSICLENS_API_KEY": "from-env", "FORENSICLENS_PERSIST_DIR": "/keep",
        ])
        #expect(configuration.host == "0.0.0.0")
        #expect(configuration.port == 8181)
        #expect(configuration.workers == 3)
        #expect(configuration.reportTTL == 120)
        #expect(configuration.apiKey == "from-env")
        #expect(configuration.persistDirectory == "/keep")
    }

    @Test func dashboardAndPluginOptionsAreRead() throws {
        let defaults = try parse([])
        #expect(defaults.maxBatchFiles == 50)
        #expect(defaults.pluginsDirectory == nil)
        let options = try parse(["--max-batch-files", "200", "--plugins", "/plugins"])
        #expect(options.maxBatchFiles == 200)
        #expect(options.pluginsDirectory == "/plugins")
        let variables = try parse([], environment: ["FORENSICLENS_MAX_BATCH_FILES": "7", "FORENSICLENS_SERVER_PLUGINS": "/p"])
        #expect(variables.maxBatchFiles == 7)
        #expect(variables.pluginsDirectory == "/p")
        // The CLI's variable doesn't make the server run native code.
        #expect(try parse([], environment: ["FORENSICLENS_PLUGINS": "/p"]).pluginsDirectory == nil)
        #expect(throws: ServerConfigurationError.self) { try parse(["--max-batch-files", "0"]) }
    }

    @Test func optionsWinOverTheEnvironment() throws {
        let configuration = try parse(["--port", "7000"], environment: ["FORENSICLENS_PORT": "8181", "FORENSICLENS_WORKERS": "3"])
        #expect(configuration.port == 7000)
        #expect(configuration.workers == 3)
    }

    @Test func emptyVariablesAreIgnored() throws {
        let configuration = try parse([], environment: ["FORENSICLENS_PORT": "", "FORENSICLENS_API_KEY": ""])
        #expect(configuration.port == 8080)
        #expect(configuration.apiKey == nil)
    }

    @Test func theAPIKeyFileWinsAndIsTrimmed() throws {
        let directory = TestFiles.temporaryDirectory("key")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("key")
        try Data("  file-key\n".utf8).write(to: file)
        let configuration = try parse(["--api-key-file", file.path], environment: ["FORENSICLENS_API_KEY": "env-key"])
        #expect(configuration.apiKey == "file-key")

        try Data("\n".utf8).write(to: file)
        #expect(throws: ServerConfigurationError.self) { try parse(["--api-key-file", file.path]) }
        #expect(throws: ServerConfigurationError.unreadableAPIKeyFile("/nonexistent/key")) {
            try parse(["--api-key-file", "/nonexistent/key"])
        }
    }

    @Test func helpIsRecognized() throws {
        #expect(try ServerConfiguration.parse(arguments: ["--help"], environment: [:]) == .help)
        #expect(try ServerConfiguration.parse(arguments: ["--port", "1", "-h"], environment: [:]) == .help)
        #expect(ServerConfiguration.usage.contains("--persist-dir"))
        #expect(ServerConfiguration.usage.contains("Not a hardened internet-facing service"))
    }

    @Test func badInputIsAnError() {
        #expect(throws: ServerConfigurationError.unknownOption("--tls")) { try parse(["--tls"]) }
        #expect(throws: ServerConfigurationError.missingValue("--port")) { try parse(["--port"]) }
        #expect(throws: ServerConfigurationError.missingValue("--port")) { try parse(["--port", "--workers", "2"]) }
        for (option, value) in [("--port", "0"), ("--port", "70000"), ("--port", "http"), ("--workers", "0"),
                                ("--queue-capacity", "-1"), ("--report-ttl", "0"), ("--max-upload-mb", "0")] {
            #expect(throws: ServerConfigurationError.self, "\(option) \(value)") { try parse([option, value]) }
        }
        #expect(throws: ServerConfigurationError.self) { try parse([], environment: ["FORENSICLENS_PORT": "x"]) }
    }

    @Test func errorsReadClearly() {
        #expect(ServerConfigurationError.invalidValue("--port", "0", "expected a whole number from 1 to 65535").description
            == "invalid value \"0\" for --port: expected a whole number from 1 to 65535")
        #expect(ServerConfigurationError.unknownOption("--tls").description == "unknown option \"--tls\" (see --help)")
    }

    @Test func anInvalidAnalysisConfigStopsStartup() async throws {
        let directory = TestFiles.temporaryDirectory("config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("forensiclens.yaml")
        try Data("ela:\n  quality: not-a-number\n".utf8).write(to: file)
        var configuration = ServerConfiguration.forTests()
        configuration.configPath = file.path
        await #expect(throws: (any Error).self) {
            try await withServer(configuration) { _, _ in }
        }
    }
}
