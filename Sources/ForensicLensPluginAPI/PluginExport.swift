import Foundation
import CForensicLensPlugin

/// Turns a plugin's Swift detectors into the C table ForensicLens loads.
///
/// A plugin's whole entry point is:
///
/// ```swift
/// @_cdecl("forensiclens_plugin_v1")
/// public func forensiclensPluginV1() -> UnsafeRawPointer {
///     PluginExport.register([FlatRegionsDetector(), ClippingDetector()])
/// }
/// ```
///
/// The table's functions decode each request, run the detector it names,
/// and encode its finding -- or, if it throws, the error -- so nothing a
/// detector does can corrupt the bytes the host reads back.
public enum PluginExport {
    private static let lock = NSLock()
    private static var registered: [any ForensicDetector] = []
    private static var table: UnsafeMutablePointer<FLPluginV1>?

    /// Registers `detectors` and returns the table the entry point hands to
    /// ForensicLens. Calling it again replaces the detectors and returns the
    /// same table.
    public static func register(_ detectors: [any ForensicDetector]) -> UnsafeRawPointer {
        lock.lock()
        defer { lock.unlock() }
        registered = detectors
        if let table {
            return UnsafeRawPointer(table)
        }
        let pointer = UnsafeMutablePointer<FLPluginV1>.allocate(capacity: 1)
        pointer.initialize(to: FLPluginV1(
            api_version: UInt32(FL_PLUGIN_API_VERSION),
            describe: { PluginExport.describe() },
            analyze: { request, length in PluginExport.analyze(request, length) },
            release: { buffer in PluginExport.release(buffer) }
        ))
        table = pointer
        return UnsafeRawPointer(pointer)
    }

    static func detectors() -> [any ForensicDetector] {
        lock.lock()
        defer { lock.unlock() }
        return registered
    }

    // MARK: - The table's functions

    static func describe() -> FLBuffer {
        buffer(PluginWire.encodeDescriptions(detectors()))
    }

    static func analyze(_ request: UnsafePointer<UInt8>?, _ length: Int64) -> FLBuffer {
        guard let request, length > 0 else {
            return buffer(PluginWire.encodeResponse(.failure("empty request")))
        }
        let bytes = Array(UnsafeBufferPointer(start: request, count: Int(length)))
        return buffer(PluginWire.encodeResponse(respond(to: bytes)))
    }

    static func release(_ buffer: FLBuffer) {
        buffer.data?.deallocate()
    }

    /// The response to an encoded request: decode it, find the detector,
    /// and run it on an input kind it supports.
    public static func respond(to request: [UInt8]) -> PluginWire.Response {
        let decoded: (detector: String, input: PluginInput)
        do {
            decoded = try PluginWire.decodeRequest(request)
        } catch {
            return .failure("\(error)")
        }
        guard let detector = detectors().first(where: { $0.identifier == decoded.detector }) else {
            return .failure("this plugin has no detector \"\(decoded.detector)\"")
        }
        guard detector.inputKinds.contains(decoded.input.kind) else {
            return .failure("\(detector.identifier) doesn't examine \(decoded.input.kind.rawValue) input")
        }
        do {
            return .finding(try detector.analyze(decoded.input))
        } catch {
            return .failure("\(error)")
        }
    }

    /// A copy of `bytes` the host frees through `release`.
    static func buffer(_ bytes: [UInt8]) -> FLBuffer {
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, bytes.count))
        bytes.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                pointer.initialize(from: base, count: bytes.count)
            }
        }
        return FLBuffer(data: pointer, length: Int64(bytes.count))
    }
}
