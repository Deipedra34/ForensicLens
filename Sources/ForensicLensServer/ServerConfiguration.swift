import Foundation

/// Everything the server is configured with.
public struct ServerConfiguration: Sendable, Equatable {
    /// The address to listen on. Loopback by default, so the server is
    /// reachable from this machine only until it's deliberately exposed.
    public var host: String = "127.0.0.1"
    public var port: Int = 8080

    public init() {}
}
