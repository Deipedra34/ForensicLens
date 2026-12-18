import Foundation
import Vapor

/// Requires the configured API key in each request's `X-API-Key` header.
///
/// This is basic access control for a trusted network, not authentication
/// in any stronger sense: one shared key, sent in the clear unless a
/// reverse proxy in front adds TLS. The comparison takes the same time
/// wherever the keys differ, so response timing doesn't reveal how much of
/// a guess was right.
struct APIKeyMiddleware: AsyncMiddleware {
    static let headerName = "X-API-Key"

    let key: String

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard let supplied = request.headers.first(name: Self.headerName), Self.constantTimeEquals(supplied, key) else {
            throw APIError.unauthorized
        }
        return try await next.respond(to: request)
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8)
        let right = Array(b.utf8)
        var difference = UInt8(truncatingIfNeeded: left.count ^ right.count)
        if left.count != right.count {
            difference |= 1
        }
        for index in 0..<max(left.count, right.count) {
            let x = index < left.count ? left[index] : 0
            let y = index < right.count ? right[index] : 0
            difference |= x ^ y
        }
        return difference == 0
    }
}
