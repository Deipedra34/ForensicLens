import Foundation
import ForensicLensPluginAPI

/// How one call into a plugin ended.
public enum PluginCallResult: Equatable, Sendable {
    /// The plugin answered: a finding, or an error it reported.
    case response(PluginWire.Response)
    /// It didn't answer within the timeout, in seconds.
    case timedOut(Double)
    /// Its process died (process isolation only): a crash, an abort, a signal.
    case crashed(String)
    /// The call couldn't be made, or the answer couldn't be read.
    case failed(String)
}

/// Runs calls into one plugin library.
public protocol PluginRunner: Sendable {
    func call(_ request: [UInt8], timeout: TimeInterval) -> PluginCallResult
}

/// Calls a plugin loaded into this process, on a separate thread, giving up
/// after the timeout.
///
/// A thread can't be stopped safely from outside, so a call that times out
/// is abandoned rather than ended: it keeps running in the background, and
/// the plugin is marked unusable (`PluginHealth`) so it isn't called again.
/// A crash inside the plugin crashes ForensicLens -- use process isolation
/// to contain those.
public struct InProcessRunner: PluginRunner {
    public let plugin: NativePlugin

    public init(plugin: NativePlugin) {
        self.plugin = plugin
    }

    public func call(_ request: [UInt8], timeout: TimeInterval) -> PluginCallResult {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let plugin = self.plugin
        let thread = Thread {
            let result: PluginCallResult
            do {
                result = .response(try plugin.analyze(request))
            } catch {
                result = .failed("\(error)")
            }
            box.set(result)
            done.signal()
        }
        // Detectors may recurse or keep large arrays on the stack; give them
        // as much as a main thread gets.
        thread.stackSize = 8 << 20
        thread.start()
        guard done.wait(timeout: .now() + timeout) == .success else {
            return .timedOut(timeout)
        }
        return box.get() ?? .failed("the plugin call ended without a result")
    }

    /// The call's result, handed from its thread under a lock.
    final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: PluginCallResult?

        func set(_ result: PluginCallResult) {
            lock.lock()
            value = result
            lock.unlock()
        }

        func get() -> PluginCallResult? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}

/// Which plugins have stopped being usable during this run, and why.
///
/// After a plugin times out or crashes, calling it again on every remaining
/// frame or file would only repeat the wait (or the crash), so it's skipped
/// for the rest of the run and every later finding says why.
public final class PluginHealth: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [String: String] = [:]

    public init() {}

    /// Why `plugin` is no longer called, or `nil` if it still is.
    public func reason(for plugin: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return reasons[plugin]
    }

    /// Stops calling `plugin`, keeping the first reason given.
    public func disable(_ plugin: String, reason: String) {
        lock.lock()
        if reasons[plugin] == nil { reasons[plugin] = reason }
        lock.unlock()
    }
}
