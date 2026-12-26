// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "forensiclens",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "ForensicLens",
            targets: ["ForensicLens"]
        ),
        .library(
            name: "VideoForensics",
            targets: ["VideoForensics"]
        ),
        .library(
            name: "AudioForensics",
            targets: ["AudioForensics"]
        ),
        .library(
            name: "ReportSigning",
            targets: ["ReportSigning"]
        ),
        // What a plugin depends on to provide detectors. See
        // docs/writing-a-plugin.md.
        .library(
            name: "ForensicLensPluginAPI",
            targets: ["ForensicLensPluginAPI"]
        ),
        .executable(
            name: "forensiclens-cli",
            targets: ["forensiclens-cli"]
        ),
        .executable(
            name: "forensiclens-eval",
            targets: ["forensiclens-eval"]
        ),
        // Runs plugin calls in a process of their own; installed next to
        // forensiclens-cli.
        .executable(
            name: "forensiclens-plugin-host",
            targets: ["forensiclens-plugin-host"]
        ),
        // A plugin library that misbehaves on purpose, for the tests only
        // (`swift build --product ForensicLensTestPlugin`).
        .library(
            name: "ForensicLensTestPlugin",
            type: .dynamic,
            targets: ["ForensicLensTestPlugin"]
        ),
        // The example plugin (Examples/FlatRegionsPlugin), built as the
        // shared library a plugins directory holds
        // (`swift build --product ExampleFlatRegionsPlugin`).
        .library(
            name: "ExampleFlatRegionsPlugin",
            type: .dynamic,
            targets: ["ExampleFlatRegionsPlugin"]
        )
    ],
    dependencies: [
        // swift-crypto: Apple's open-source, cross-platform Swift
        // cryptography library (CryptoKit's API, backed by BoringSSL on
        // Linux). Used only by `ReportSigning` for SHA-256 and Ed25519;
        // nothing else in the package depends on it, and the image library
        // still builds with nothing but the Swift toolchain.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0")
    ],
    targets: [
        // MARK: - C image decoding primitives
        //
        // All non-Swift code lives in these two C targets. `CStbImage`
        // exposes a small, minimal C API for decoding BMP and PPM/PGM pixel
        // data plus a best-effort baseline JPEG entry point. Nothing outside
        // of `ImageDecoding` ever imports either module directly, which
        // keeps every other part of the package free of C types, unsafe
        // pointers, and platform-specific decoding quirks.
        .target(
            name: "CStbImage",
            path: "Sources/CStbImage",
            publicHeadersPath: "include"
        ),

        // `CImageCodecs` decodes HEIF/HEIC and WebP through libheif and
        // libwebp, which it opens with dlopen() at run time instead of
        // linking at build time. The package still builds with nothing but
        // the Swift toolchain (on every platform, including WebAssembly),
        // and installing either library later turns its format on without
        // a rebuild. See README.md, "Supported Formats".
        .target(
            name: "CImageCodecs",
            path: "Sources/CImageCodecs",
            publicHeadersPath: "include",
            linkerSettings: [
                // dlopen()/dlsym() live in libdl on glibc older than 2.34.
                .linkedLibrary("dl", .when(platforms: [.linux]))
            ]
        ),

        // MARK: - Swift image decoding boundary
        //
        // `ImageDecoding` is the ONLY module permitted to `import CStbImage`
        // or `CImageCodecs`. It converts raw C buffers into the pure-Swift
        // `PixelBuffer` value type and never leaks C types across its
        // public API.
        .target(
            name: "ImageDecoding",
            dependencies: ["CStbImage", "CImageCodecs"],
            path: "Sources/ImageDecoding"
        ),

        // MARK: - Core forensic analysis library
        .target(
            name: "ForensicLens",
            dependencies: ["ImageDecoding"],
            path: "Sources/ForensicLens"
        ),

        // MARK: - HTML visual report
        //
        // Renders a finished `ForensicReport` as a self-contained HTML page
        // (embedded image, per-analyzer region overlays, breakdown) plus the
        // batch `index.html`. Kept as its own target so report rendering
        // only ever consumes analyzer output and can't reach into how the
        // analyzers compute it. Pure string/data generation -- no
        // platform-specific frameworks.
        .target(
            name: "HTMLReporting",
            dependencies: ["ForensicLens", "ImageDecoding"],
            path: "Sources/HTMLReporting"
        ),

        // MARK: - Audio forensics (optional)
        //
        // The audio checks -- waveform discontinuities, background-noise
        // consistency, and codec re-encoding traces -- as pure functions of
        // decoded samples (and, for the codec checks, packet sizes). Nothing
        // here decodes a file: `VideoForensics` extracts audio through the
        // same ffmpeg/ffprobe processes it decodes video with, so there is
        // one decode path and no audio library. Like video support, it's
        // optional; `ForensicLens` doesn't depend on it.
        .target(
            name: "AudioForensics",
            dependencies: ["ForensicLens"],
            path: "Sources/AudioForensics"
        ),

        // MARK: - Report signing (chain of custody)
        //
        // Hashes an analyzed file and the reports generated from it, records
        // them with the tool version, time, detectors, and configuration, and
        // signs that record with the user's Ed25519 key; verifies it later.
        // Cryptography is never implemented here: hashing and signing come
        // from swift-crypto, an audited library. Kept apart from report
        // generation and the CLI so its interface stays narrow and testable,
        // and so it doesn't depend on (or change) any analysis code.
        .target(
            name: "ReportSigning",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")],
            path: "Sources/ReportSigning"
        ),

        // MARK: - Plugin API
        //
        // The interface third-party detectors are written against. A plugin
        // is a shared library that exports one C function returning a table
        // of C function pointers (`CForensicLensPlugin`); everything that
        // crosses it is bytes -- JSON and raw pixels or samples -- so the
        // host and a plugin never share Swift types and can be built
        // separately, by different compilers, without breaking each other.
        // `ForensicLensPluginAPI` turns Swift `ForensicDetector` values into
        // that table, and is all a plugin links. It depends on nothing else
        // in the package.
        .target(
            name: "CForensicLensPlugin",
            path: "Sources/CForensicLensPlugin",
            publicHeadersPath: "include"
        ),
        .target(
            name: "ForensicLensPluginAPI",
            dependencies: ["CForensicLensPlugin"],
            path: "Sources/ForensicLensPluginAPI"
        ),

        // The host side: plugin manifests and their validation, discovery,
        // loading with dlopen, per-plugin timeouts and process isolation, and
        // adapters that make plugin detectors ordinary analyzers. Kept out of
        // `ForensicLens`, which neither depends on it nor knows it exists:
        // with no plugins, everything builds and runs as it always has.
        .target(
            name: "ForensicLensPlugins",
            dependencies: ["ForensicLens", "ImageDecoding", "VideoForensics", "AudioForensics", "ForensicLensPluginAPI", "CForensicLensPlugin"],
            path: "Sources/ForensicLensPlugins",
            linkerSettings: [
                // dlopen()/dlsym() live in libdl on glibc older than 2.34.
                .linkedLibrary("dl", .when(platforms: [.linux]))
            ]
        ),

        // One plugin call in its own process, so a plugin that crashes or
        // hangs takes down only this helper (see `PluginsConfig.Isolation`).
        .executableTarget(
            name: "forensiclens-plugin-host",
            dependencies: ["ForensicLensPlugins", "ForensicLensPluginAPI"],
            path: "Sources/forensiclens-plugin-host"
        ),

        // MARK: - Video forensics (optional)
        //
        // Samples frames from a video and runs the image analyzers on them,
        // plus checks that only make sense across frames (encoding-structure
        // anomalies, sensor-noise consistency over time). Decoding goes
        // through the `ffmpeg` and `ffprobe` executables, run as separate
        // processes when a video is analyzed -- never linked -- so neither
        // this target nor anything else in the package needs FFmpeg to
        // build, and image analysis never needs it to run. `ForensicLens`
        // doesn't depend on this target and knows nothing about video. See
        // README.md, "Video Forensics".
        //
        // It is the FFmpeg-backed media module: it also extracts audio
        // tracks (from videos and from standalone audio files) for the
        // checks in `AudioForensics`.
        .target(
            name: "VideoForensics",
            dependencies: ["ForensicLens", "ImageDecoding", "AudioForensics"],
            path: "Sources/VideoForensics"
        ),

        // MARK: - Shared batch processing
        //
        // Directory scanning, per-file fault isolation, and the bounded
        // concurrent runner behind `forensiclens-cli batch` (including its
        // per-image HTML report hook). Pulled out of
        // the CLI target into its own library so `forensiclens-eval` can
        // reuse the exact same skip-don't-abort behavior on a dataset --
        // an executable target can't depend on another executable target
        // on Windows (see `BenchmarkReporting` below for the same reason).
        .target(
            name: "BatchProcessing",
            dependencies: ["ForensicLens", "ImageDecoding", "HTMLReporting"],
            path: "Sources/BatchProcessing"
        ),

        // MARK: - Command line interface
        .executableTarget(
            name: "forensiclens-cli",
            dependencies: ["ForensicLens", "ImageDecoding", "HTMLReporting", "BatchProcessing", "VideoForensics", "ReportSigning", "ForensicLensPlugins", "ForensicLensPluginAPI"],
            path: "Sources/forensiclens-cli"
        ),

        // MARK: - Job queue
        //
        // The bounded, in-memory job queue behind the REST API server's
        // asynchronous endpoints: job statuses and the transitions allowed
        // between them, a fixed number of workers, a cap on how many jobs
        // may wait, and expiry of finished jobs. Pure Swift with no
        // dependencies (it knows nothing about HTTP or about analysis), so
        // its state machine is tested on its own in JobQueueTests.
        .target(
            name: "JobQueue",
            path: "Sources/JobQueue"
        ),

        // The state behind the server's review dashboard: which files a
        // batch holds, how far each has got, what the reviewer decided, and
        // sorting, filtering and exporting them. No HTTP and no analysis of
        // its own, so all of it is tested without a server.
        .target(
            name: "BatchReview",
            dependencies: ["ForensicLens", "JobQueue"],
            path: "Sources/BatchReview"
        ),

        // MARK: - Benchmark JSON schema
        //
        // The `BenchmarkResult` / `BenchmarkReport` Codable model shared by
        // `forensiclens-benchmark` (which writes it via `--json`) and
        // `forensiclens-readme-updater` (which reads it back). Pulled out
        // into its own library target, rather than having one executable
        // target depend on the other directly, since SwiftPM/lld-link
        // can't link one executable target as a dependency of another on
        // Windows.
        .target(
            name: "BenchmarkReporting",
            path: "Sources/BenchmarkReporting"
        ),

        // MARK: - Benchmark harness
        //
        // Backs the script in scripts/benchmark/. Kept as its own tiny
        // executable target, rather than a shell script alone, so it can
        // call directly into ForensicLensEngine and PixelBuffer instead of
        // shelling out through the CLI's file-based interface.
        .executableTarget(
            name: "forensiclens-benchmark",
            dependencies: ["ForensicLens", "ImageDecoding", "BenchmarkReporting"],
            path: "Sources/forensiclens-benchmark"
        ),

        // MARK: - README benchmark-table updater
        //
        // Backs scripts/benchmark/update-readme.sh. Reads the JSON that
        // `forensiclens-benchmark --json` writes and regenerates the
        // Markdown table between README.md's BENCHMARK-TABLE-START/END
        // markers, leaving the rest of the file untouched. Kept as its own
        // target (rather than folded into the CLI or the benchmark
        // executable) so its table-rendering and marker-replacement logic
        // can be exercised directly from ForensicLensTests.
        .executableTarget(
            name: "forensiclens-readme-updater",
            dependencies: ["BenchmarkReporting"],
            path: "Sources/forensiclens-readme-updater"
        ),

        // MARK: - Accuracy evaluation
        //
        // Runs the full ForensicLensEngine pipeline over a locally stored,
        // labeled dataset of authentic vs. tampered images (e.g. CASIA,
        // obtained separately by the user) and reports precision, recall,
        // F1, accuracy, and a confusion matrix, optionally across a sweep
        // of suspicion-score thresholds. Never downloads anything: it only
        // reads a dataset that's already on disk.
        .executableTarget(
            name: "forensiclens-eval",
            dependencies: ["ForensicLens", "ImageDecoding", "BatchProcessing"],
            path: "Sources/forensiclens-eval"
        ),

        // MARK: - Example plugin
        //
        // A complete plugin, outside Sources/ to make clear it isn't part of
        // ForensicLens: it depends on ForensicLensPluginAPI alone, as a plugin
        // in its own package would.
        .target(
            name: "ExampleFlatRegionsPlugin",
            dependencies: ["ForensicLensPluginAPI"],
            path: "Examples/FlatRegionsPlugin/Sources"
        ),

        // MARK: - Tests

        // The test plugin's code: well-behaved, slow, crashing, and throwing
        // detectors, built as a real shared library for the plugin tests.
        .target(
            name: "ForensicLensTestPlugin",
            dependencies: ["ForensicLensPluginAPI"],
            path: "Tests/PluginFixtures/ForensicLensTestPlugin"
        ),
        .testTarget(
            name: "ForensicLensTests",
            dependencies: ["ForensicLens", "ImageDecoding", "HTMLReporting", "BatchProcessing", "VideoForensics", "AudioForensics", "ReportSigning", "ForensicLensPluginAPI", "CForensicLensPlugin", "ForensicLensPlugins", "forensiclens-plugin-host", "forensiclens-cli", "forensiclens-readme-updater", "forensiclens-eval", "BenchmarkReporting"],
            path: "Tests/ForensicLensTests"
        ),
        .testTarget(
            name: "JobQueueTests",
            dependencies: ["JobQueue"],
            path: "Tests/JobQueueTests"
        ),
        .testTarget(
            name: "BatchReviewTests",
            dependencies: ["BatchReview", "ForensicLens", "JobQueue"],
            path: "Tests/BatchReviewTests"
        )
    ]
)

// MARK: - REST API server (macOS and Linux)
//
// `forensiclens-server` serves the same analysis pipeline over HTTP (see
// README.md, "REST API & Docker"). It's built on Vapor, a widely used,
// cross-platform Swift server framework on top of SwiftNIO, for the same
// reason report signing uses swift-crypto: HTTP parsing, multipart
// uploads, and connection handling are easy to get subtly wrong, so this
// uses a maintained implementation instead of a hand-rolled one.
//
// Everything here is additive. The library and CLI targets above don't
// depend on Vapor, so `swift build --product forensiclens-cli` (or
// `--target ForensicLens`) never compiles it. Vapor and SwiftNIO don't
// support Windows, so on Windows these targets aren't declared at all and
// the rest of the package builds and tests exactly as before.
#if !os(Windows)
package.dependencies.append(
    .package(url: "https://github.com/vapor/vapor.git", from: "4.115.0")
)
package.products.append(
    .executable(name: "forensiclens-server", targets: ["forensiclens-server"])
)
package.targets += [
    // Routing, request handling, and the glue between an upload and the
    // analyzers. The analysis itself always happens in the existing
    // library targets, which this only calls into.
    .target(
        name: "ForensicLensServer",
        dependencies: [
            .product(name: "Vapor", package: "vapor"),
            "ForensicLens", "ImageDecoding", "VideoForensics", "AudioForensics", "JobQueue", "BatchReview", "ForensicLensPlugins",
        ],
        path: "Sources/ForensicLensServer",
        // The review dashboard's page, compiled into the executable so the
        // server stays a single file.
        resources: [.embedInCode("Dashboard/Assets")]
    ),
    // The executable: reads its options and runs the server.
    .executableTarget(
        name: "forensiclens-server",
        dependencies: ["ForensicLensServer"],
        path: "Sources/forensiclens-server"
    ),
    // HTTP-level tests of the server, through Vapor's in-memory test client.
    .testTarget(
        name: "ForensicLensServerTests",
        dependencies: [
            "ForensicLensServer", "JobQueue", "ForensicLens", "ImageDecoding",
            .product(name: "VaporTesting", package: "vapor"),
        ],
        path: "Tests/ForensicLensServerTests"
    ),
]
#endif
