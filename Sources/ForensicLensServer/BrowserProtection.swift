import Foundation
import Vapor

/// Refuses state-changing requests another website made the browser send.
///
/// A page on any site can make a browser POST to 127.0.0.1. Browsers say
/// where a request comes from in `Sec-Fetch-Site`, or `Origin` in older
/// ones, and a page can't change either. A request with neither comes from
/// something that isn't a browser, such as curl, and nobody else's page is
/// behind it.
struct CrossSiteRequestMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard Self.isAllowed(method: request.method, headers: request.headers) else {
            throw APIError(status: .forbidden, code: "cross_site_request",
                           message: "this request came from another website; only the dashboard itself can change a batch")
        }
        return try await next.respond(to: request)
    }

    static func isAllowed(method: HTTPMethod, headers: HTTPHeaders) -> Bool {
        if method == .GET || method == .HEAD || method == .OPTIONS { return true }
        if let site = headers.first(name: "Sec-Fetch-Site") {
            return site == "same-origin" || site == "none"
        }
        guard let origin = headers.first(name: .origin) else { return true }
        // "null" (a sandboxed frame, a file) has no "://" and is refused.
        guard let host = headers.first(name: .host), let scheme = origin.range(of: "://") else { return false }
        return origin[scheme.upperBound...].lowercased() == host.lowercased()
    }
}

/// Refuses requests addressed to an unexpected host name when no API key
/// protects the server.
///
/// It stops DNS rebinding: a website that points its own name at 127.0.0.1
/// becomes same-origin with this server, so the browser lets it read every
/// answer. The browser still sends that name as the host. An IP address
/// can't be rebound, and with an API key the website is missing the key.
struct ExpectedHostMiddleware: AsyncMiddleware {
    /// The host the server was told to listen on, which is always expected.
    let configuredHost: String

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        if let host = request.headers.first(name: .host), !isExpected(host) {
            throw APIError(status: .forbidden, code: "host_not_allowed",
                           message: "without an API key, batches are only served at localhost or an IP address; set an API key to use another host name")
        }
        return try await next.respond(to: request)
    }

    func isExpected(_ header: String) -> Bool {
        let name = Self.hostName(header).lowercased()
        return name == "localhost" || name == configuredHost.lowercased() || Self.isIPAddress(name)
    }

    static func isIPAddress(_ name: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, name, &v4) == 1 || inet_pton(AF_INET6, name, &v6) == 1
    }

    /// The host without its port or an IPv6 address's brackets.
    static func hostName(_ header: String) -> String {
        if header.hasPrefix("["), let end = header.firstIndex(of: "]") {
            return String(header[header.index(after: header.startIndex)..<end])
        }
        return header.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? header
    }
}

/// Adds the headers that keep untrusted text harmless in a browser, to
/// errors as well.
///
/// Scripts, styles and requests are limited to this server's own files, and
/// `require-trusted-types-for` makes the browser refuse any attempt to
/// insert a string as HTML, so even a mistake in the dashboard's code can't
/// turn a file name into markup.
struct SecurityHeadersMiddleware: AsyncMiddleware {
    static let contentSecurityPolicy = [
        "default-src 'none'", "script-src 'self'", "style-src 'self'", "connect-src 'self'",
        // The previews are files the reviewer picked, shown from memory.
        "img-src 'self' blob:",
        "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
        "require-trusted-types-for 'script'", "trusted-types 'none'",
    ].joined(separator: "; ")

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await APIErrorMiddleware().respond(to: request, chainingTo: next)
        response.headers.replaceOrAdd(name: .contentSecurityPolicy, value: Self.contentSecurityPolicy)
        response.headers.replaceOrAdd(name: .xContentTypeOptions, value: "nosniff")
        response.headers.replaceOrAdd(name: .xFrameOptions, value: "DENY")
        response.headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
        response.headers.replaceOrAdd(name: "Cross-Origin-Resource-Policy", value: "same-origin")
        response.headers.replaceOrAdd(name: "Cross-Origin-Opener-Policy", value: "same-origin")
        // Results mustn't outlive the batch in the browser's cache.
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }
}
