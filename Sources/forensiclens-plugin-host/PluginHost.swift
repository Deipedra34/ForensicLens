import Foundation
import ForensicLensPluginAPI
import ForensicLensPlugins

/// `forensiclens-plugin-host`: runs one plugin call in a process of its own.
///
/// ForensicLens starts it for each call into a plugin (with process
/// isolation, the default): `forensiclens-plugin-host <library>` reads an
/// encoded request on standard input, loads the library, runs the request,
/// and writes the encoded response to standard output. With `--describe`
/// instead of reading a request, it writes the API version the library was
/// built for and its detector list (a `PluginDescription`). If
/// the plugin crashes or hangs, only this process is lost: ForensicLens
/// sees it die, or kills it at the timeout, and carries on.
///
/// Exit status: 0 with a response written; 2 if the library can't be loaded
/// (the reason on standard error); 64 for a usage error.
@main
struct PluginHost {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let library = arguments.last, !library.hasPrefix("-"), arguments.count <= 2 else {
            fail("usage: forensiclens-plugin-host [--describe] <plugin library>", status: 64)
        }
        let plugin: NativePlugin
        do {
            plugin = try NativePlugin.load(library)
        } catch {
            fail("\(error)", status: 2)
        }

        if arguments.first == "--describe" {
            do {
                let description = PluginDescription(apiVersion: plugin.apiVersion, detectors: try plugin.describe())
                let data = try JSONEncoder().encode(description)
                FileHandle.standardOutput.write(data)
            } catch {
                fail("\(error)", status: 2)
            }
            exit(0)
        }

        let request = [UInt8](FileHandle.standardInput.readDataToEndOfFile())
        let response: [UInt8]
        do {
            response = PluginWire.encodeResponse(try plugin.analyze(request))
        } catch {
            response = PluginWire.encodeResponse(.failure("\(error)"))
        }
        FileHandle.standardOutput.write(Data(response))
        exit(0)
    }

    static func fail(_ message: String, status: Int32) -> Never {
        if let data = ("forensiclens-plugin-host: " + message + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
        exit(status)
    }
}
