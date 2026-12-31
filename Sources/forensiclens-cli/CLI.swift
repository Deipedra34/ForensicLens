import Foundation
import BatchProcessing
import ForensicLens
import HTMLReporting
import ImageDecoding
import VideoForensics
import AudioForensics
import ForensicLensPlugins
import ForensicLensPluginAPI

/// Command-line front end for the ForensicLens library.
///
/// This is a hand-rolled argument parser rather than a dependency on
/// swift-argument-parser: the surface area here is small (a handful of
/// subcommands and flags), and keeping `Package.swift` free of
/// dependencies keeps the whole project buildable offline with nothing
/// beyond the Swift toolchain itself.
enum CLI {
    /// File extensions `batch` picks up when `--extensions` isn't given:
    /// JPEG and PNG as before, plus HEIF/HEIC and WebP, so phone photos are
    /// found without any extra flag.
    static let defaultBatchExtensions: [String] = ImageFormat.jpeg.fileExtensions + ImageFormat.png.fileExtensions
        + ImageFormat.heif.fileExtensions + ImageFormat.webp.fileExtensions

    static func run(arguments: [String]) async -> Int32 {
        guard arguments.count > 1 else {
            printUsage()
            return 1
        }

        let command = arguments[1]
        if command == "--help" || command == "-h" || command == "help" {
            printUsage()
            return 0
        }
        if command == "formats" {
            print(FormatsCommand.report())
            return 0
        }

        let parsed = parseArguments(arguments.dropFirst(2))

        if command == "batch" {
            return await runBatch(parsed)
        }
        if command == "generate-keypair" {
            return SigningCommands.generateKeypair(parsed)
        }
        if command == "verify-report" {
            return SigningCommands.verifyReport(parsed)
        }
        if command == "detectors" {
            return runDetectors(parsed)
        }
        if command == "info" {
            return runInfo(parsed)
        }

        guard let imagePath = parsed.positionals.first else {
            eprint("Error: missing <image-path> argument.")
            printUsage()
            return 1
        }

        let jsonOutput = parsed.flags.contains("--json")
        let configPath = parsed.options["--config"] ?? "forensiclens.yaml"

        let tilingOverride: TilingOverride
        let htmlReportPath: String?
        let output: ReportOutput
        do {
            tilingOverride = try parseTilingOverride(parsed)
            htmlReportPath = try pathOption("--html-report", in: parsed)
            output = try ReportOutput.parse(parsed)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        do {
            let config = try applyingNarrativeOption(parsed, to: applyingReferenceOption(parsed, to: applyingFeatureMatchingFlag(parsed, to: ConfigLoader.load(contentsOfFile: configPath))))
            let disabled = try disabledDetectors(parsed)
            let plugins = try loadPlugins(parsed, config: config, disabled: disabled)

            let requested: Set<String>?
            switch command {
            case "report":
                requested = nil
            case "ela", "metadata", "clone", "doublecompression", "prnu", "cfa", "jpegghost", "thumbnail", "aigenerated", "noiselevel":
                requested = [command]
            case GOPFinding.analyzerID, CrossFramePRNUFinding.analyzerID:
                requested = [command]
            case AudioFindings.spliceID, AudioFindings.codecID, AudioFindings.noiseID:
                requested = [command]
            default:
                // A plugin detector's identifier runs just that detector.
                guard let detector = plugins.detectors.first(where: { $0.identifier == command }) else {
                    eprint("Error: unknown command \"\(command)\".")
                    printUsage()
                    return 1
                }
                guard detector.enabled || disabled.contains(command) else {
                    eprint("Error: \(command) (plugin \(detector.plugin.name)) is disabled for this run (plugins.disabled).")
                    return 1
                }
                requested = [command]
            }
            let only = try applyingDisabled(disabled, to: requested, plugins: plugins)
            let pluginDetector = plugins.detectors.first { $0.identifier == command }

            // A video container (recognized from the file's leading bytes,
            // or for an unreadable header from its extension) goes to video
            // analysis; everything else is read as an image, as always.
            if VideoContainer.detect(fileAt: imagePath) != nil {
                if let pluginDetector, let problem = pluginInputProblem(pluginDetector, accepts: [.video, .audio], file: imagePath, kind: "a video") {
                    eprint("Error: \(problem)")
                    return 1
                }
                let mediaConfig = try applyingAudioOptions(parsed, to: applyingVideoOptions(parsed, to: config))
                return runVideo(path: imagePath, command: command, only: only, config: mediaConfig, plugins: plugins, json: jsonOutput, htmlReportPath: htmlReportPath, output: output)
            }
            if AudioContainer.detect(fileAt: imagePath) != nil {
                if let pluginDetector, let problem = pluginInputProblem(pluginDetector, accepts: [.audio], file: imagePath, kind: "an audio file") {
                    eprint("Error: \(problem)")
                    return 1
                }
                let mediaConfig = try applyingAudioOptions(parsed, to: applyingVideoOptions(parsed, to: config))
                return runAudio(path: imagePath, command: command, only: only, config: mediaConfig, plugins: plugins, json: jsonOutput, htmlReportPath: htmlReportPath, output: output)
            }
            if let only, only.isSubset(of: videoOnlyCommands) {
                eprint("Error: \(command) analyzes video files, and \"\(imagePath)\" isn't one (or isn't a container ForensicLens recognizes).")
                return 1
            }
            if let only, only.isSubset(of: audioOnlyCommands) {
                eprint("Error: \(command) analyzes audio, and \"\(imagePath)\" is neither an audio file nor a video ForensicLens recognizes.")
                return 1
            }
            if let pluginDetector, let problem = pluginInputProblem(pluginDetector, accepts: [.image], file: imagePath, kind: "an image") {
                eprint("Error: \(problem)")
                return 1
            }
            let mediaOptions = Array(videoOptions.keys) + Array(audioOptions.keys)
            if let option = mediaOptions.sorted().first(where: { parsed.options[$0] != nil || parsed.flags.contains($0) }) {
                throw CLIError.videoOptionForImage(option)
            }

            let rawBytes = try readFile(imagePath)
            let image = try ImageData.load(rawBytes, options: config.imageLoadOptions)
            let prnuReference = try loadPRNUReference(for: config, running: only)
            let engine = ForensicLensEngine(config: config, prnuReference: prnuReference,
                                            additionalAnalyzers: plugins.imageAnalyzers(), catalog: plugins.imageCatalog)

            let report = engine.run(on: image, only: only, tiling: tilingOverride)
            if let warning = metadataOnlyWarning(for: image) {
                // stderr, so `--json` output on stdout stays pipeable.
                eprint(warning)
            }
            try output.emit(jsonOutput ? try jsonString(for: report) : report.textReport)

            if let htmlReportPath {
                let html = HTMLReportGenerator().render(report: report, image: image, sourcePath: imagePath)
                try writeFile(html, to: htmlReportPath)
                // stderr, so `--json` output on stdout stays pipeable.
                eprint("HTML report written to \(htmlReportPath)")
            }
            try output.sign(input: imagePath, json: jsonOutput, htmlReport: htmlReportPath, kind: "image", command: command,
                            detectors: report.findings.map(\.analyzerID), configuration: config)
            return 0
        } catch {
            eprint("Error: \(error)")
            return 1
        }
    }

    /// The warning printed when an image was loaded without its pixels (a
    /// CMYK or 12-bit JPEG, or any JPEG with `decoding.jpegPixels: false`):
    /// its score then rests on metadata checks alone, which a bare number
    /// doesn't show. `nil` when the pixels were decoded.
    static func metadataOnlyWarning(for image: ImageData) -> String? {
        guard image.pixels == nil else { return nil }
        let reason = image.pixelDecodingFailure.map { ": \($0)" } ?? ""
        return "Warning: only metadata checks could run on this image, because its pixels weren't decoded\(reason)"
    }

    // MARK: - Info

    /// Handles `info`: describes an image file without analyzing it (see
    /// `InfoCommand`).
    private static func runInfo(_ parsed: ParsedArguments) -> Int32 {
        guard let path = parsed.positionals.first else {
            eprint("Error: missing <image-path> argument.")
            return 1
        }
        do {
            let config = try ConfigLoader.load(contentsOfFile: parsed.options["--config"] ?? "forensiclens.yaml")
            let info = try InfoCommand.info(path: path, bytes: readFile(path), options: config.imageLoadOptions)
            print(parsed.flags.contains("--json") ? try jsonString(for: info) : InfoCommand.text(info))
            return 0
        } catch {
            eprint("Error: \(error)")
            return 1
        }
    }

    // MARK: - Detectors

    /// Handles `detectors`: lists the built-in checks and the plugin
    /// detectors this run would load (see `DetectorsCommand`).
    private static func runDetectors(_ parsed: ParsedArguments) -> Int32 {
        do {
            let config = try ConfigLoader.load(contentsOfFile: parsed.options["--config"] ?? "forensiclens.yaml")
            let disabled = try disabledDetectors(parsed)
            // The listing shows what was skipped itself, so nothing is logged.
            let plugins = try loadPlugins(parsed, config: config, disabled: disabled, log: false)
            _ = try applyingDisabled(disabled, to: nil, plugins: plugins)
            print(DetectorsCommand.report(plugins: plugins, disabled: disabled))
            return 0
        } catch {
            eprint("Error: \(error)")
            return 1
        }
    }

    // MARK: - Video

    /// Commands that only make sense for a video.
    static let videoOnlyCommands: Set<String> = [GOPFinding.analyzerID, CrossFramePRNUFinding.analyzerID]

    /// Handles `report`, `gop`, `prnutemporal`, or a single image check on
    /// a video file: samples frames, runs the checks (see `VideoAnalyzer`),
    /// and prints the video report as text or JSON.
    private static func runVideo(path: String, command: String, only: Set<String>?, config: ForensicLensConfig, plugins: PluginSet, json: Bool, htmlReportPath: String?,
                                 output: ReportOutput) -> Int32 {
        guard htmlReportPath == nil else {
            eprint("Error: --html-report is available for images only; use --json for a video's complete report.")
            return 1
        }
        do {
            let prnuReference = try loadPRNUReference(for: config, running: only)
            let analyzer = try VideoAnalyzer.make(config: config, prnuReference: prnuReference, extraFrameAnalyzers: plugins.frameAnalyzers(),
                                                  extraAudioChecks: plugins.audioChecks(), catalog: plugins.videoCatalog)
            let report = try analyzer.analyze(path: path, only: only)
            if let skipped = report.audioSkipped {
                // stderr, so `--json` output on stdout stays pipeable.
                eprint("Warning: the audio track was skipped: \(skipped)")
            }
            try output.emit(json ? try jsonString(for: report) : VideoReportTextRenderer.render(report))
            try output.sign(input: path, json: json, htmlReport: nil, kind: "video", command: command,
                            detectors: report.report.findings.map(\.analyzerID), configuration: config)
            return 0
        } catch VideoForensicsError.noVideoStream {
            // An audio-only file in a video container (an M4A without its
            // own brand, Matroska or WebM audio): analyze its audio instead.
            return runAudio(path: path, command: command, only: only, config: config, plugins: plugins, json: json, htmlReportPath: nil, output: output)
        } catch {
            eprint("Error: \(error)")
            return 1
        }
    }

    // MARK: - Audio

    /// Commands that only make sense for audio.
    static let audioOnlyCommands: Set<String> = Set(AudioFindings.allIDs)

    /// Command-line options for audio, and the `audio:` config keys they
    /// override for one run.
    static let audioOptions: [String: String] = [
        "--max-audio-duration": "maximumDuration",
    ]

    /// Applies the audio options on top of the loaded config's `audio:`
    /// section; values are validated with the rest of it (`AudioConfig.parse`).
    /// Not `private`, so `ForensicLensTests` can exercise it directly.
    static func applyingAudioOptions(_ parsed: ParsedArguments, to config: ForensicLensConfig) throws -> ForensicLensConfig {
        var updated = config
        var settings = config.moduleSettings["audio"] ?? [:]
        for (option, key) in audioOptions.sorted(by: { $0.key < $1.key }) {
            if parsed.flags.contains(option) { throw CLIError.missingOptionValue(option) }
            guard let value = parsed.options[option] else { continue }
            settings[key] = value
        }
        updated.moduleSettings["audio"] = settings.isEmpty ? nil : settings
        return updated
    }

    /// Handles `report`, `audiosplice`, `audiocodec`, or `audionoise` on an
    /// audio file: decodes its audio, runs the checks (see `AudioAnalyzer`),
    /// and prints the audio report as text or JSON. An image or video check
    /// asked for on an audio file has nothing to run on, which is an error.
    private static func runAudio(path: String, command: String, only: Set<String>?, config: ForensicLensConfig, plugins: PluginSet, json: Bool, htmlReportPath: String?,
                                 output: ReportOutput) -> Int32 {
        guard htmlReportPath == nil else {
            eprint("Error: --html-report is available for images only; use --json for an audio file's complete report.")
            return 1
        }
        let pluginAudioIDs = Set(plugins.detectors(for: .audio).map(\.identifier))
        let audioChecks = only.map { $0.intersection(audioOnlyCommands.union(pluginAudioIDs)) }
        if let audioChecks, audioChecks.isEmpty {
            eprint("Error: that check doesn't apply to audio; use report, audiosplice, audiocodec, or audionoise.")
            return 1
        }
        do {
            let analyzer = try AudioAnalyzer.make(config: config, extraChecks: plugins.audioChecks(), catalog: plugins.audioCatalog)
            let report = try analyzer.analyze(path: path, only: audioChecks)
            try output.emit(json ? try jsonString(for: report) : AudioReportTextRenderer.render(report))
            try output.sign(input: path, json: json, htmlReport: nil, kind: "audio", command: command,
                            detectors: report.report.findings.map(\.analyzerID), configuration: config)
            return 0
        } catch {
            eprint("Error: \(error)")
            return 1
        }
    }

    /// Command-line options for video sampling, and the `video:` config
    /// keys they override for one run.
    static let videoOptions: [String: String] = [
        "--sample-every": "sampleEverySeconds",
        "--sample-every-frames": "sampleEveryFrames",
        "--max-frames": "maximumFrames",
        "--max-frame-size": "maximumFrameDimension",
        "--ffmpeg": "ffmpegPath",
    ]

    /// Applies the video sampling options on top of the loaded config's
    /// `video:` section. Values are validated with the rest of that section
    /// (`VideoConfig.parse`), so a bad one fails with the same message as in
    /// the file. `--sample-every` switches back to time-based sampling even
    /// if the config samples every Nth frame. Not `private`, so
    /// `ForensicLensTests` can exercise it directly.
    static func applyingVideoOptions(_ parsed: ParsedArguments, to config: ForensicLensConfig) throws -> ForensicLensConfig {
        var updated = config
        var settings = config.moduleSettings["video"] ?? [:]
        for (option, key) in videoOptions.sorted(by: { $0.key < $1.key }) {
            if parsed.flags.contains(option) { throw CLIError.missingOptionValue(option) }
            guard let value = parsed.options[option] else { continue }
            settings[key] = value
            if option == "--sample-every", parsed.options["--sample-every-frames"] == nil {
                settings["sampleEveryFrames"] = "0"
            }
        }
        updated.moduleSettings["video"] = settings.isEmpty ? nil : settings
        return updated
    }

    // MARK: - batch subcommand

    /// Handles `forensiclens-cli batch <path>... [options]`: scans each
    /// directory given for images (and takes each image file given as-is),
    /// runs the same `ForensicLensEngine` pipeline used by the single-image
    /// commands above against every one of them concurrently, and writes
    /// out a combined report. With `--fail-threshold`, it then exits
    /// non-zero if any image scored at or above it -- what lets CI and
    /// pre-commit hooks treat a detection as a failing check.
    ///
    /// Broken into its own function (rather than folded into `run`) since
    /// it's a genuinely different flow -- a directory positional instead of
    /// an image path, its own flag set, and an async pipeline -- not just
    /// another case of the single-image switch above it.
    private static func runBatch(_ parsed: ParsedArguments) async -> Int32 {
        let inputPaths = parsed.positionals
        guard let firstInput = inputPaths.first else {
            eprint("Error: missing <directory> argument.")
            printUsage()
            return 1
        }
        // Shown in the report header, and used as the root that HTML report
        // names are made relative to. With several inputs (e.g. the file
        // list a pre-commit hook passes) there's no single directory, so
        // report names fall back to each file's own name.
        let directory = inputPaths.count == 1 ? firstInput : inputPaths.joined(separator: ", ")
        let sourceRoot = inputPaths.count == 1 ? firstInput : ""

        let recursive = !parsed.flags.contains("--no-recursive")

        let extensions = Set(
            (parsed.options["--extensions"] ?? defaultBatchExtensions.joined(separator: ","))
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !extensions.isEmpty else {
            eprint("Error: --extensions must list at least one extension.")
            return 1
        }

        let maxConcurrency: Int
        if let raw = parsed.options["--max-concurrency"] {
            guard let value = Int(raw), value > 0 else {
                eprint("Error: --max-concurrency must be a positive integer, got \"\(raw)\".")
                return 1
            }
            maxConcurrency = value
        } else {
            maxConcurrency = max(1, ProcessInfo.processInfo.activeProcessorCount)
        }

        let formatRaw = parsed.options["--format"] ?? "text"
        guard let format = BatchOutputFormat(rawValue: formatRaw) else {
            eprint("Error: unknown format \"\(formatRaw)\". Use text, json, or csv.")
            return 1
        }

        let failThreshold: Double?
        do {
            failThreshold = try parseFailThreshold(parsed)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        let configPath = parsed.options["--config"] ?? "forensiclens.yaml"

        let config: ForensicLensConfig
        let plugins: PluginSet
        let batchOnly: Set<String>?
        do {
            config = try applyingNarrativeOption(parsed, to: applyingReferenceOption(parsed, to: applyingFeatureMatchingFlag(parsed, to: ConfigLoader.load(contentsOfFile: configPath))))
            let disabled = try disabledDetectors(parsed)
            plugins = try loadPlugins(parsed, config: config, disabled: disabled)
            batchOnly = try applyingDisabled(disabled, to: nil, plugins: plugins)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        let tilingOverride: TilingOverride
        let htmlReportDirectory: String?
        let htmlReportThreshold: Double
        do {
            tilingOverride = try parseTilingOverride(parsed)
            htmlReportDirectory = try pathOption("--html-report-dir", in: parsed)
            htmlReportThreshold = try parseHTMLReportThreshold(parsed, reportDirectory: htmlReportDirectory)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        let files: [String]
        do {
            files = try BatchFileScanner(extensions: extensions, recursive: recursive).scanFiles(in: inputPaths)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        guard !files.isEmpty else {
            eprint("No matching image files found in \"\(directory)\" (extensions: \(extensions.sorted().joined(separator: ", "))).")
            return 1
        }

        var htmlReports: BatchHTMLReportOptions?
        if let htmlReportDirectory {
            do {
                try FileManager.default.createDirectory(atPath: htmlReportDirectory, withIntermediateDirectories: true)
            } catch {
                eprint("Error: could not create HTML report directory \"\(htmlReportDirectory)\": \(error)")
                return 1
            }
            htmlReports = BatchHTMLReportOptions(directory: htmlReportDirectory, threshold: htmlReportThreshold, sourceRoot: sourceRoot, files: files)
        }

        // Built once, before any image is analyzed, and shared by every
        // concurrent analysis in the batch.
        let prnuReference: PRNUReferenceFingerprint?
        do {
            prnuReference = try loadPRNUReference(for: config, running: batchOnly)
        } catch {
            eprint("Error: \(error)")
            return 1
        }

        let engine = ForensicLensEngine(config: config, prnuReference: prnuReference, additionalAnalyzers: plugins.imageAnalyzers(), catalog: plugins.imageCatalog)
        let analyzer = BatchFileAnalyzer(engine: engine, tiling: tilingOverride, htmlReports: htmlReports, only: batchOnly)
        let results = await BatchRunner.run(files: files, analyzer: analyzer, maxConcurrency: maxConcurrency, onFileComplete: BatchRunner.logProgressToStandardError)

        if let htmlReports {
            do {
                let indexPath = try htmlReports.writeIndex(for: results, scannedDirectory: directory)
                eprint("HTML reports index written to \(indexPath)")
            } catch {
                eprint("Error: could not write HTML report index: \(error)")
                return 1
            }
        }

        let report = BatchReport(directory: directory, results: results)
        let rendered: String
        do {
            rendered = try BatchReportFormatter.render(report, as: format)
        } catch {
            eprint("Error: could not render report: \(error)")
            return 1
        }

        if let outputPath = parsed.options["--output"] {
            do {
                try rendered.write(toFile: outputPath, atomically: true, encoding: .utf8)
            } catch {
                eprint("Error: could not write output file \"\(outputPath)\": \(error)")
                return 1
            }
        } else {
            print(rendered)
        }

        if let failThreshold {
            let failing = report.entries(scoringAtLeast: failThreshold)
            if !failing.isEmpty {
                eprint("\(failing.count) image(s) scored at or above --fail-threshold \(formatScore(failThreshold)):")
                for entry in failing {
                    eprint("  \(entry.filePath): \(formatScore(entry.score ?? 0)) (\(entry.verdict ?? ""))")
                }
                return failThresholdExitCode
            }
        }

        return 0
    }

    /// Exit status for a batch run where some image met `--fail-threshold`.
    /// Distinct from the `1` every other error returns, so a CI script can
    /// tell "an image was flagged" apart from "the scan itself broke".
    static let failThresholdExitCode: Int32 = 2

    private static func formatScore(_ score: Double) -> String {
        score == score.rounded() ? String(Int(score)) : String(format: "%.1f", score)
    }

    // MARK: - shared helpers

    private static func eprint(_ message: String) {
        guard let data = (message + "\n").data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }

    /// Flags this CLI recognizes that take no following value.
    private static let valuelessFlags: Set<String> = ["--json", "--no-recursive", "--no-tiling", "--no-feature-matching", "--no-plugins"]

    /// Applies `--no-feature-matching` on top of the loaded config: turns
    /// off clone detection's rotation/scale-tolerant feature-matching pass
    /// for this run, leaving block matching (and every other setting) as
    /// configured. The same as `featureMatchingEnabled: false` under
    /// `cloneDetection` in forensiclens.yaml, for a one-off run without
    /// editing the file. Not `private`, so `ForensicLensTests` can exercise
    /// it directly via `@testable import`.
    static func applyingFeatureMatchingFlag(_ parsed: ParsedArguments, to config: ForensicLensConfig) -> ForensicLensConfig {
        guard parsed.flags.contains("--no-feature-matching") else { return config }
        var updated = config
        updated.cloneDetection.featureMatchingEnabled = false
        return updated
    }

    /// Applies `--reference <folder>` on top of the loaded config: sets the
    /// folder PRNU analysis builds its camera fingerprint from, overriding
    /// `referenceFolder` under `prnu` in forensiclens.yaml. Giving it while
    /// PRNU analysis is disabled is an error, not a silently ignored flag.
    /// Not `private`, so `ForensicLensTests` can exercise it directly.
    static func applyingReferenceOption(_ parsed: ParsedArguments, to config: ForensicLensConfig) throws -> ForensicLensConfig {
        guard let folder = try pathOption("--reference", in: parsed) else { return config }
        guard config.prnu.enabled else { throw CLIError.referenceWithPRNUDisabled }
        var updated = config
        updated.prnu.referenceFolder = folder
        return updated
    }

    /// Applies `--narrative brief|full|off` on top of the loaded config:
    /// `brief` and `full` set the narrative's verbosity (and turn it on),
    /// `off` leaves only the calibrated confidence and the technical
    /// details. Overrides the `report` section of forensiclens.yaml for
    /// one run. Not `private`, so `ForensicLensTests` can exercise it directly.
    static func applyingNarrativeOption(_ parsed: ParsedArguments, to config: ForensicLensConfig) throws -> ForensicLensConfig {
        if parsed.flags.contains("--narrative") {
            throw CLIError.missingOptionValue("--narrative")
        }
        guard let raw = parsed.options["--narrative"] else { return config }
        var updated = config
        switch raw.lowercased() {
        case "off", "none", "false":
            updated.report.narrative = false
        default:
            guard let verbosity = NarrativeVerbosity(rawValue: raw.lowercased()) else {
                throw CLIError.invalidNarrative(raw)
            }
            updated.report.narrative = true
            updated.report.narrativeVerbosity = verbosity
        }
        return updated
    }

    /// Builds the PRNU reference fingerprint `config` names, if there is
    /// one and PRNU analysis is among the analyzers this run uses (`only`,
    /// with `nil` meaning all of them). Building it processes every
    /// reference image, so it's done once per run, never per analyzed image.
    static func loadPRNUReference(for config: ForensicLensConfig, running only: Set<String>?) throws -> PRNUReferenceFingerprint? {
        if let only, !only.contains("prnu") { return nil }
        guard let fingerprint = try PRNUReferenceFingerprint.loadIfConfigured(config.prnu, loadOptions: config.imageLoadOptions) else { return nil }
        let lowConfidence = fingerprint.imageCount < PRNUReferenceFingerprint.recommendedImageCount
            ? " (fewer than \(PRNUReferenceFingerprint.recommendedImageCount): low confidence)"
            : ""
        // stderr, so `--json` output on stdout stays pipeable.
        eprint("PRNU reference fingerprint built from \(fingerprint.imageCount) image(s)\(lowConfidence).")
        return fingerprint
    }

    /// Builds a `TilingOverride` from `--tile-size <n>` / `--no-tiling`,
    /// shared by both the single-image commands and `batch` since tiling
    /// is transparent to both -- see `TilingOverride`'s doc comment for
    /// what each flag does. Not `private`, so `ForensicLensTests` can
    /// exercise this flag-parsing directly via `@testable import`.
    static func parseTilingOverride(_ parsed: ParsedArguments) throws -> TilingOverride {
        let disableTiling = parsed.flags.contains("--no-tiling")

        guard let rawTileSize = parsed.options["--tile-size"] else {
            return TilingOverride(disableTiling: disableTiling)
        }
        guard !disableTiling else {
            throw CLIError.conflictingTilingFlags
        }
        guard let tileSize = Int(rawTileSize), tileSize > 0 else {
            throw CLIError.invalidTileSize(rawTileSize)
        }
        return TilingOverride(forcedTileSize: tileSize)
    }

    /// Returns the value of a path-valued option such as `--html-report`,
    /// or `nil` if it wasn't given. An option passed as the very last
    /// argument with no value lands in `parsed.flags` (see
    /// `parseArguments`); that's reported as an error rather than silently
    /// producing no report.
    static func pathOption(_ name: String, in parsed: ParsedArguments) throws -> String? {
        if let value = parsed.options[name] {
            guard !value.isEmpty else { throw CLIError.missingOptionValue(name) }
            return value
        }
        if parsed.flags.contains(name) {
            throw CLIError.missingOptionValue(name)
        }
        return nil
    }

    /// Parses `--html-report-threshold <score>` (default 0, i.e. any
    /// non-zero score gets a report). Only meaningful alongside
    /// `--html-report-dir`, so giving it alone is an error rather than a
    /// silently ignored flag.
    static func parseHTMLReportThreshold(_ parsed: ParsedArguments, reportDirectory: String?) throws -> Double {
        guard let raw = parsed.options["--html-report-threshold"] else {
            if parsed.flags.contains("--html-report-threshold") {
                throw CLIError.missingOptionValue("--html-report-threshold")
            }
            return 0
        }
        guard reportDirectory != nil else {
            throw CLIError.thresholdWithoutReportDirectory
        }
        guard let value = Double(raw), value.isFinite, value >= 0, value <= 100 else {
            throw CLIError.invalidHTMLReportThreshold(raw)
        }
        return value
    }

    /// Parses `--fail-threshold <score>`: when given, `batch` exits with
    /// `failThresholdExitCode` after printing its report if any image's
    /// score meets or exceeds it. Off (`nil`) unless given, so a plain
    /// `batch` run always exits 0 on success, as it always has.
    static func parseFailThreshold(_ parsed: ParsedArguments) throws -> Double? {
        guard let raw = parsed.options["--fail-threshold"] else {
            if parsed.flags.contains("--fail-threshold") {
                throw CLIError.missingOptionValue("--fail-threshold")
            }
            return nil
        }
        guard let value = Double(raw), value.isFinite, value >= 0, value <= 100 else {
            throw CLIError.invalidFailThreshold(raw)
        }
        return value
    }

    struct ParsedArguments {
        let positionals: [String]
        let flags: Set<String>
        let options: [String: String]
    }

    private static func parseArguments(_ arguments: ArraySlice<String>) -> ParsedArguments {
        var positionals: [String] = []
        var flags: Set<String> = []
        var options: [String: String] = [:]

        var iterator = arguments.makeIterator()
        while let arg = iterator.next() {
            guard arg.hasPrefix("--") else {
                positionals.append(arg)
                continue
            }
            if let equalsIndex = arg.firstIndex(of: "=") {
                let key = String(arg[arg.startIndex..<equalsIndex])
                let value = String(arg[arg.index(after: equalsIndex)...])
                options[key] = value
            } else if valuelessFlags.contains(arg) {
                flags.insert(arg)
            } else if let value = iterator.next() {
                options[arg] = value
            } else {
                flags.insert(arg)
            }
        }
        return ParsedArguments(positionals: positionals, flags: flags, options: options)
    }

    private static func readFile(_ path: String) throws -> [UInt8] {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw CLIError.fileNotFound(path)
        }
        return [UInt8](data)
    }

    private static func writeFile(_ contents: String, to path: String) throws {
        do {
            try contents.write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            throw CLIError.cannotWriteFile(path, "\(error)")
        }
    }

    private static func jsonString<Report: Encodable>(for report: Report) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        return String(decoding: data, as: UTF8.self)
    }

    private static func printUsage() {
        print("""
        ForensicLens -- image and video manipulation forensics

        USAGE:
          forensiclens-cli <command> <image-path> [--json] [--config <path>] [--html-report <path>]
          forensiclens-cli <command> <video-path> [--json] [--config <path>] [video options]
          forensiclens-cli batch <directory|file>... [options]
          forensiclens-cli formats
          forensiclens-cli info <image-path> [--json] [--config <path>]
          forensiclens-cli detectors [--plugins <dir>] [--disable <ids>]
          forensiclens-cli generate-keypair <path-prefix>
          forensiclens-cli verify-report <report> --public-key <file> [--input <file>]

        COMMANDS:
          report              Run every enabled analyzer and print a combined report.
          ela                 Run only Error Level Analysis.
          metadata            Run only EXIF/metadata analysis.
          clone               Run only copy-move (clone) detection.
          doublecompression   Run only double JPEG compression detection.
          prnu                Run only PRNU sensor-noise analysis.
          cfa                 Run only CFA demosaicing consistency analysis.
          jpegghost           Run only JPEG ghost detection.
          thumbnail           Run only the EXIF thumbnail consistency check.
          aigenerated         Run only the AI-generated image check (spectral
                               upsampling artifacts + absence of camera sensor
                               noise; signals, not a verdict).
          noiselevel          Run only the noise-level consistency check (fast:
                               flags blocks noticeably smoother or noisier than
                               the rest of the image; a supporting signal and
                               pre-check alongside prnu, not a replacement).
          gop                 Video only: check the encoding structure (keyframe
                               spacing, timestamps, frame prediction) for signs
                               of cutting, inserting, or splicing. Fast: no
                               frame is decoded.
          prnutemporal        Video only: check that the camera sensor's noise
                               stays consistent across the sampled frames.
          audiosplice         Audio (or a video's audio track): look for breaks
                               in the waveform where recordings were cut together.
          audiocodec          Audio: look for stretches encoded at another
                               bandwidth or bitrate, and earlier encodes.
          audionoise          Audio: check that the background noise stays the same.
          <plugin detector>   Run only that plugin detector (e.g. example.flatregions);
                               `detectors` lists the identifiers.
          batch               Scan directories and/or image files and print one summary report.
          formats             List the image formats this build handles, and whether the
                               libheif/libwebp libraries for HEIF/HEIC and WebP were found;
                               then the video and audio formats, and whether ffmpeg was found.
          info                Describe an image without analyzing it: format, size, whether
                               its pixels decode (and why not), and for a JPEG its coding,
                               chroma subsampling and estimated quality.
          detectors           List every detector: the built-in checks and those loaded
                               plugins provide, with what each examines and whether it
                               runs. Plugins that couldn't load are listed with the reason.
          generate-keypair    Create an Ed25519 keypair for signing reports:
                               <prefix>.key (private: keep it secret) and <prefix>.pub.
          verify-report       Check a signed report against its custody record,
                               signature, and the signer's public key. Exits 0 if it
                               verifies, 3 if it doesn't (wrong key, altered record,
                               invalid signature, modified report, input mismatch).
          help                Show this message.

        OPTIONS (report / ela / metadata / clone / doublecompression / prnu / cfa / jpegghost / thumbnail / aigenerated / noiselevel):
          --json           Print the report as JSON instead of plain text.
          --html-report <path>
                           Also write a self-contained HTML report to <path>:
                            the image with each analyzer's flagged regions
                            overlaid, per-analyzer layer toggles, and the
                            full findings breakdown.
          --config <path>  Path to a forensiclens.yaml config file.
                            Defaults to ./forensiclens.yaml; missing files
                            fall back to built-in defaults.
          --tile-size <n>  Force this tile size and enable tiling, even
                            below forensiclens.yaml's tilingThreshold.
                            Useful for comparing tiled vs. non-tiled output
                            on the same image. Cannot combine with --no-tiling.
          --no-tiling      Force single-block processing, even above
                            tilingThreshold. Cannot combine with --tile-size.
          --no-feature-matching
                           Skip clone detection's rotation/scale-tolerant
                            feature-matching pass and run block matching
                            only (faster; misses rotated/rescaled clones).
          --reference <folder>
                           Build a PRNU fingerprint from the images in
                            <folder> (several unedited, full-resolution
                            shots from one camera; 10+ recommended) and
                            check whether the image's sensor noise
                            matches it. Overrides prnu.referenceFolder.
          --narrative <brief|full|off>
                           How much plain-language explanation the report
                            includes: brief (default: headline, summary, key
                            findings, caveats), full (adds a walkthrough of
                            every check), or off (only the calibrated
                            confidence and technical details). Overrides
                            report.narrative / report.narrativeVerbosity.

        PLUGINS (any command that analyzes files, and detectors):
          --plugins <dir>  Load plugins from <dir> for this run. Overrides
                            plugins.directory; without either, plugins come from
                            $FORENSICLENS_PLUGINS or ~/.forensiclens/plugins, if set
                            or present. What loaded, and what was skipped and why,
                            is logged to stderr.
          --no-plugins     Run with the built-in checks only.
          --disable <ids>  Comma-separated detectors not to run this time, built-in
                            or plugin (e.g. --disable prnu,example.clipping).
          Plugins run with ForensicLens's own privileges and aren't sandboxed: install
          only plugins you trust. See docs/writing-a-plugin.md.

        SIGNING (any image, video, or audio report):
          --output <file>  Write the report to <file> instead of printing it.
          --sign-with <keyfile>
                           Sign the report: hash the analyzed file and the report
                            (and the --html-report, if any), record them with the
                            version, time, detectors, and configuration in
                            <file>.custody.json, and sign that record with the
                            private key into <file>.custody.sig. Needs --output.
          --timestamp-url <url>
                           Also get an RFC 3161 trusted timestamp for the
                            signature from this authority (only a hash is sent),
                            saved as <file>.custody.tsr. Needs --sign-with.

        OPTIONS (verify-report):
          --public-key <file>
                           The signer's public key (required).
          --input <file>   Also confirm this is the file that was analyzed.
          --record <file>, --signature <file>
                           The custody record and signature, if not next to the
                            report as <report>.custody.json and .custody.sig.

        VIDEO FILES:
          Videos (MP4, MOV, MKV, WebM, AVI, MPEG-TS, FLV, ...) are recognized
          automatically and need ffmpeg and ffprobe (see README.md, "Video
          Forensics"). report runs every image check on sampled frames plus gop
          and prnutemporal; an image check's command (clone, prnu, ...) runs just
          that check on the frames. --json gives the complete report, with every
          sampled frame's findings; --html-report is for images only.

        AUDIO FILES:
          Audio files (WAV, AIFF, MP3, AAC, M4A, FLAC, Ogg/Opus) are recognized
          automatically and, like video, need ffmpeg and ffprobe (see README.md,
          "Audio Forensics"). report runs every audio check; a video's audio
          track is analyzed along with its frames.

        OPTIONS (audio):
          --max-audio-duration <seconds>
                           Analyze only the first <seconds> of the track
                            (default 600; 0 for all of it). Overrides
                            audio.maximumDuration.
          --ffmpeg <path>  As for video.

        OPTIONS (video):
          --sample-every <seconds>
                           Sample one frame every <seconds> (default 2).
                            Overrides video.sampleEverySeconds.
          --sample-every-frames <n>
                           Sample every <n>th frame instead.
                            Overrides video.sampleEveryFrames.
          --max-frames <n> Analyze at most <n> frames (default 12), spread over
                            the whole video. Each frame costs about as much as
                            one photo of the same size. Overrides
                            video.maximumFrames.
          --max-frame-size <px>
                           Scale frames down to at most <px> on their larger
                            side first (faster; weakens prnu and cfa).
                            Overrides video.maximumFrameDimension.
          --ffmpeg <path>  The ffmpeg executable, or the directory holding
                            ffmpeg and ffprobe. Overrides video.ffmpegPath.
          --config, --narrative, --reference, --no-feature-matching
                           As for images; they apply to every sampled frame.

        OPTIONS (batch):
          --no-recursive        Only scan the top-level directory, skip subdirectories.
          --extensions <list>   Comma-separated list of file extensions to treat as
                                 images. Defaults to "\(defaultBatchExtensions.joined(separator: ","))".
          --max-concurrency <n> Maximum number of images analyzed at once. Defaults
                                 to the number of available CPU cores.
          --format <fmt>        Report format: text (default), json, or csv.
          --output <path>       Write the report to a file instead of stdout.
          --html-report-dir <path>
                                Write one HTML report per image scoring above
                                 the threshold into <path>, plus an index.html
                                 linking them all, highest score first.
          --html-report-threshold <score>
                                Minimum score (exclusive) for an HTML report.
                                 Defaults to 0: any non-zero score.
          --fail-threshold <score>
                                After printing the report, exit with status 2
                                 if any image scored at or above <score>
                                 (0-100). Off by default. 70, where the
                                 "likely manipulated" verdict starts, is a
                                 sensible value for CI.
          --config <path>       Same as above.
          --tile-size <n>       Same as above, applied to every file in the batch.
          --no-tiling           Same as above, applied to every file in the batch.
          --no-feature-matching Same as above, applied to every file in the batch.
          --reference <folder>  Same as above; the fingerprint is built once and
                                 every file in the batch is checked against it.
          --narrative <brief|full|off>
                                Same as above, for each image's report (HTML
                                 reports and JSON output carry it).

        EXAMPLES:
          forensiclens-cli report photo.jpg
          forensiclens-cli report screenshot.png --narrative full
          forensiclens-cli report IMG_0001.HEIC
          forensiclens-cli ela photo.jpg --json
          forensiclens-cli report photo.bmp --html-report photo-report.html
          forensiclens-cli clone photo.ppm --config custom.yaml
          forensiclens-cli report large-photo.bmp --tile-size 512
          forensiclens-cli report large-photo.bmp --no-tiling
          forensiclens-cli clone photo.ppm --no-feature-matching
          forensiclens-cli prnu photo.ppm
          forensiclens-cli prnu photo.ppm --reference camera-reference/
          forensiclens-cli cfa photo.ppm
          forensiclens-cli jpegghost photo.jpg
          forensiclens-cli thumbnail camera-photo.jpg
          forensiclens-cli aigenerated render.bmp
          forensiclens-cli noiselevel photo.ppm --html-report noise.html
          forensiclens-cli batch photos/
          forensiclens-cli batch photos/ --no-recursive --extensions bmp,ppm
          forensiclens-cli batch photos/ --format json --output report.json
          forensiclens-cli batch photos/ --html-report-dir reports/ --html-report-threshold 45
          forensiclens-cli batch new-1.jpg new-2.png --fail-threshold 70
          forensiclens-cli formats
          forensiclens-cli detectors --plugins ~/my-plugins
          forensiclens-cli report photo.bmp --plugins ~/my-plugins --disable cfa
          forensiclens-cli example.flatregions photo.bmp --plugins ~/my-plugins
          forensiclens-cli report clip.mp4
          forensiclens-cli report clip.mov --sample-every 0.5 --max-frames 40
          forensiclens-cli gop clip.mp4 --json
          forensiclens-cli prnutemporal interview.mkv --sample-every-frames 15
          forensiclens-cli report interview.wav
          forensiclens-cli audiosplice voicemail.m4a --json
          forensiclens-cli report podcast.mp3 --max-audio-duration 0
          forensiclens-cli generate-keypair ~/.forensiclens/custody
          forensiclens-cli report photo.jpg --output photo-report.txt --sign-with ~/.forensiclens/custody.key
          forensiclens-cli verify-report photo-report.txt --public-key custody.pub --input photo.jpg
        """)
    }
}

enum CLIError: Error, CustomStringConvertible {
    case fileNotFound(String)
    case cannotWriteFile(String, String)
    case invalidTileSize(String)
    case conflictingTilingFlags
    case missingOptionValue(String)
    case invalidHTMLReportThreshold(String)
    case thresholdWithoutReportDirectory
    case invalidFailThreshold(String)
    case referenceWithPRNUDisabled
    case invalidNarrative(String)
    case videoOptionForImage(String)
    case signingNeedsOutput
    case timestampNeedsSigning
    case invalidTimestampURL(String)
    case conflictingPluginOptions
    case unknownDetector(String)
    case disabledCommand(String)

    var description: String {
        switch self {
        case .fileNotFound(let path):
            return "Could not read file at \"\(path)\"."
        case .cannotWriteFile(let path, let reason):
            return "Could not write file at \"\(path)\": \(reason)"
        case .missingOptionValue(let name):
            return "\(name) requires a value."
        case .invalidHTMLReportThreshold(let value):
            return "--html-report-threshold must be a number from 0 to 100, got \"\(value)\"."
        case .thresholdWithoutReportDirectory:
            return "--html-report-threshold only applies together with --html-report-dir."
        case .invalidFailThreshold(let value):
            return "--fail-threshold must be a number from 0 to 100, got \"\(value)\"."
        case .invalidTileSize(let value):
            return "--tile-size must be a positive integer, got \"\(value)\"."
        case .conflictingTilingFlags:
            return "--tile-size and --no-tiling cannot be combined."
        case .referenceWithPRNUDisabled:
            return "--reference needs PRNU analysis, which is disabled (prnu.enabled is false in the config)."
        case .invalidNarrative(let value):
            return "--narrative must be brief, full, or off, got \"\(value)\"."
        case .videoOptionForImage(let option):
            return "\(option) applies to video and audio files only."
        case .signingNeedsOutput:
            return "--sign-with needs --output <file>: a signed report has to be a file, so its hash can be recorded and checked later."
        case .timestampNeedsSigning:
            return "--timestamp-url timestamps a signature, so it needs --sign-with <keyfile> (and --output <file>)."
        case .invalidTimestampURL(let value):
            return "--timestamp-url must be an http:// or https:// URL of an RFC 3161 timestamp authority, got \"\(value)\"."
        case .conflictingPluginOptions:
            return "--plugins and --no-plugins cannot be combined."
        case .unknownDetector(let identifier):
            return "--disable: there's no detector \"\(identifier)\"; run `forensiclens-cli detectors` to list them."
        case .disabledCommand(let identifier):
            return "\(identifier) is both the command and listed in --disable."
        }
    }
}
