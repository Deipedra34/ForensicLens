import Foundation
import ForensicLens
import ForensicLensPlugins
import ForensicLensPluginAPI
import VideoForensics
import AudioForensics

/// `forensiclens-cli detectors`: every detector a run can use -- the
/// built-in checks and those plugins provide -- with where it comes from,
/// what it examines, and whether it runs. Each identifier is also the
/// command that runs only that detector, and what `--disable` takes.
enum DetectorsCommand {
    struct Row {
        let identifier: String
        let name: String
        let source: String
        let inputs: String
        let status: String
    }

    static func rows(plugins: PluginSet, disabled: Set<String>) -> [Row] {
        var rows: [Row] = []
        func status(_ identifier: String) -> String {
            disabled.contains(identifier) ? "off (--disable)" : "on"
        }
        for identifier in ForensicLensEngine.builtInAnalyzerIDs {
            rows.append(Row(identifier: identifier, name: DetectorCatalog.builtIn.wording(for: identifier).name, source: "built-in",
                            inputs: "image, video frames", status: status(identifier)))
        }
        for identifier in [GOPFinding.analyzerID, CrossFramePRNUFinding.analyzerID] {
            rows.append(Row(identifier: identifier, name: VideoDetectors.catalog.wording(for: identifier).name, source: "built-in",
                            inputs: "video", status: status(identifier)))
        }
        for identifier in AudioFindings.allIDs {
            rows.append(Row(identifier: identifier, name: AudioDetectors.catalog.wording(for: identifier).name, source: "built-in",
                            inputs: "audio", status: status(identifier)))
        }
        for detector in plugins.detectors {
            let inputs = PluginInputKind.allCases.filter { detector.inputKinds.contains($0) }.map { kind -> String in
                kind == .video ? "video frames" : kind.rawValue
            }
            let state: String
            if detector.enabled {
                state = "on"
            } else {
                state = disabled.contains(detector.identifier) ? "off (--disable)" : "off (plugins.disabled)"
            }
            rows.append(Row(identifier: detector.identifier, name: detector.wording.name,
                            source: "plugin \(detector.plugin.name) \(detector.plugin.version)",
                            inputs: inputs.joined(separator: ", "), status: state))
        }
        return rows
    }

    static func report(plugins: PluginSet, disabled: Set<String>) -> String {
        let rows = rows(plugins: plugins, disabled: disabled)
        let idWidth = max(12, (rows.map(\.identifier.count).max() ?? 0) + 2)
        let sourceWidth = max(10, (rows.map(\.source.count).max() ?? 0) + 2)
        let inputWidth = max(8, (rows.map(\.inputs.count).max() ?? 0) + 2)
        var lines = [padded("DETECTOR", to: idWidth) + padded("SOURCE", to: sourceWidth) + padded("INPUTS", to: inputWidth) + "STATUS  NAME"]
        for row in rows {
            lines.append(padded(row.identifier, to: idWidth) + padded(row.source, to: sourceWidth) + padded(row.inputs, to: inputWidth)
                         + padded(row.status, to: 8) + "  " + row.name)
        }
        lines.append("")
        lines.append("Built-in checks can also be turned off in forensiclens.yaml; each analyzer's section says how.")
        if let directory = plugins.directory {
            lines.append("Plugins directory: \(directory.path)")
        } else {
            lines.append("No plugins directory: set plugins.directory, FORENSICLENS_PLUGINS, or create ~/.forensiclens/plugins.")
        }
        for problem in plugins.problems {
            lines.append("Plugin skipped: \(problem)")
        }
        return lines.joined(separator: "\n")
    }

    private static func padded(_ text: String, to width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }
}
