import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import CForensicLensPlugin
import ForensicLensPluginAPI

/// A plugin library loaded into this process with `dlopen`, called through
/// the C table its entry point returns.
///
/// Why `dlopen` and a C table, rather than Swift types: a plugin is built
/// separately from ForensicLens, so each has its own copy of the plugin API
/// module. Swift types from two copies aren't the same types -- casts
/// between them fail -- and Swift's binary interface for a library built
/// without library evolution isn't stable across compiler versions. A C
/// function table with bytes on both sides has neither problem, and `dlopen`
/// works the same way on macOS and Linux. (SwiftPM's own "plugins" are
/// build-time tools and can't add detectors at run time.)
///
/// Libraries are never unloaded: unloading Swift code that may have
/// registered types or left threads running isn't safe.
public final class NativePlugin: @unchecked Sendable {
    let handle: UnsafeMutableRawPointer
    let table: UnsafePointer<FLPluginV1>
    /// The library file.
    public let path: String
    /// The plugin API version the library was built against.
    public var apiVersion: Int {
        Int(table.pointee.api_version)
    }

    init(handle: UnsafeMutableRawPointer, table: UnsafePointer<FLPluginV1>, path: String) {
        self.handle = handle
        self.table = table
        self.path = path
    }

    /// Loads the library at `path` and reads its table.
    ///
    /// - Throws: `PluginLoadError.libraryUnloadable` if the dynamic loader
    ///   refuses it (wrong architecture, missing dependency, not a library),
    ///   and `.entryPointMissing` if it doesn't export the plugin entry point.
    public static func load(_ path: String) throws -> NativePlugin {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "the dynamic loader gave no reason"
            throw PluginLoadError.libraryUnloadable(reason)
        }
        guard let symbol = dlsym(handle, PluginAPIVersion.entrySymbol) else {
            throw PluginLoadError.entryPointMissing(PluginAPIVersion.entrySymbol)
        }
        typealias Entry = @convention(c) () -> UnsafeRawPointer?
        let entry = unsafeBitCast(symbol, to: Entry.self)
        guard let raw = entry() else {
            throw PluginLoadError.entryPointMissing(PluginAPIVersion.entrySymbol)
        }
        let table = UnsafePointer(raw.assumingMemoryBound(to: FLPluginV1.self))
        return NativePlugin(handle: handle, table: table, path: path)
    }

    /// The detectors the library says it provides.
    public func describe() throws -> [PluginWire.DetectorDescription] {
        guard let describe = table.pointee.describe else {
            throw PluginLoadError.detectorsMismatch("the library's table has no describe function")
        }
        return try PluginWire.decodeDescriptions(take(describe()))
    }

    /// Runs an encoded request through the library.
    public func analyze(_ request: [UInt8]) throws -> PluginWire.Response {
        guard let analyze = table.pointee.analyze else {
            return .failure("the library's table has no analyze function")
        }
        let buffer = request.withUnsafeBufferPointer { analyze($0.baseAddress, Int64($0.count)) }
        return try PluginWire.decodeResponse(take(buffer))
    }

    /// Copies a buffer the library returned, and gives it back to the library.
    func take(_ buffer: FLBuffer) -> [UInt8] {
        defer { table.pointee.release?(buffer) }
        guard let data = buffer.data, buffer.length > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.length)))
    }
}
