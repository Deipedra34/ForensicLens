import Foundation

/// Where a plugin's library file is, from its manifest.
///
/// A manifest names a base name (`ExampleFlatRegionsPlugin`); the file is
/// what SwiftPM builds a dynamic library product as on this platform
/// (`libExampleFlatRegionsPlugin.dylib` on macOS, `.so` on Linux), in the
/// manifest's own directory. The validator already keeps the name free of
/// paths; this also refuses a library that is a symbolic link leading out
/// of that directory.
public enum PluginLibraryFile {
    /// The file name of a dynamic library called `baseName` on this platform.
    public static func fileName(for baseName: String) -> String {
        #if os(macOS)
        return "lib\(baseName).dylib"
        #elseif os(Windows)
        return "\(baseName).dll"
        #else
        return "lib\(baseName).so"
        #endif
    }

    /// The library `manifest` names, in `directory`.
    ///
    /// - Throws: `PluginLoadError.libraryMissing` if there's no such file,
    ///   or `.libraryOutsidePlugin` if it resolves outside `directory`.
    public static func locate(_ manifest: PluginManifest, in directory: URL) throws -> URL {
        let file = directory.appendingPathComponent(fileName(for: manifest.library))
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw PluginLoadError.libraryMissing(file.lastPathComponent)
        }
        let resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedFile = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedFile.hasPrefix(resolvedDirectory.hasSuffix("/") ? resolvedDirectory : resolvedDirectory + "/") else {
            throw PluginLoadError.libraryOutsidePlugin(file.lastPathComponent)
        }
        return file
    }
}

/// Why a plugin wasn't loaded, after its manifest was found.
public enum PluginLoadError: Error, Equatable, CustomStringConvertible {
    case manifest(PluginManifestError)
    case libraryMissing(String)
    case libraryOutsidePlugin(String)
    case libraryUnloadable(String)
    case entryPointMissing(String)
    case apiVersionMismatch(manifest: Int, library: Int)
    case detectorsMismatch(String)
    case duplicatePlugin(String)
    case duplicateDetector(String)
    case hostUnavailable(String)

    public var description: String {
        switch self {
        case .manifest(let error):
            return "\(error)"
        case .libraryMissing(let name):
            return "its library \(name) isn't next to the manifest (build the plugin, or check \"library\" in the manifest)"
        case .libraryOutsidePlugin(let name):
            return "its library \(name) is a link to a file outside the plugin's directory"
        case .libraryUnloadable(let reason):
            return "its library couldn't be loaded: \(reason)"
        case .entryPointMissing(let symbol):
            return "its library doesn't export \(symbol) (is it a ForensicLens plugin built against this API?)"
        case .apiVersionMismatch(let manifest, let library):
            return "its manifest says plugin API version \(manifest), but its library was built for version \(library)"
        case .detectorsMismatch(let detail):
            return "its library and manifest disagree about its detectors: \(detail)"
        case .duplicatePlugin(let identifier):
            return "another plugin with the identifier \(identifier) was already loaded"
        case .duplicateDetector(let identifier):
            return "another plugin already provides detector \(identifier)"
        case .hostUnavailable(let reason):
            return "plugins can't be run in a separate process: \(reason)"
        }
    }
}
