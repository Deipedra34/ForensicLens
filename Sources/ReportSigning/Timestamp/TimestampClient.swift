import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Asks an RFC 3161 timestamp authority to timestamp a hash, over HTTP(S).
///
/// Opt-in only: nothing in ForensicLens contacts the network unless a
/// timestamp authority URL is given. What's sent is the request's 32-byte
/// hash and a random nonce, nothing else.
public struct TimestampClient {
    public let authority: URL
    /// Seconds to wait for the authority.
    public let timeout: TimeInterval

    public init(authority: URL, timeout: TimeInterval = 30) {
        self.authority = authority
        self.timeout = timeout
    }

    /// Sends `request` and returns the authority's token, after checking it
    /// covers the requested hash.
    ///
    /// - Throws: `SigningError.timestampFailed` if the authority can't be
    ///   reached, refuses, or answers with a token for something else.
    public func timestamp(_ request: TimestampRequest) throws -> (token: [UInt8], info: TimestampToken) {
        let body = try post(Data(request.der))
        switch try TimestampResponse.parse([UInt8](body)) {
        case .rejected(let status, let reason):
            throw SigningError.timestampFailed("\(authority.absoluteString) refused the request (status \(status)\(reason.isEmpty ? "" : ": \(reason)"))")
        case .granted(let token):
            let info = try TimestampToken(der: token)
            guard info.imprint == request.imprint else {
                throw SigningError.timestampFailed("\(authority.absoluteString) returned a token for a different hash")
            }
            return (token, info)
        }
    }

    func post(_ body: Data) throws -> Data {
        var request = URLRequest(url: authority, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        request.httpBody = body

        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            outcome.data = data
            outcome.status = (response as? HTTPURLResponse)?.statusCode
            outcome.error = error
            done.signal()
        }
        task.resume()
        done.wait()

        if let error = outcome.error {
            throw SigningError.timestampFailed("could not reach \(authority.absoluteString): \(error.localizedDescription)")
        }
        guard let status = outcome.status, (200..<300).contains(status) else {
            throw SigningError.timestampFailed("\(authority.absoluteString) answered HTTP \(outcome.status.map(String.init) ?? "with no status")")
        }
        guard let data = outcome.data, !data.isEmpty else {
            throw SigningError.timestampFailed("\(authority.absoluteString) answered with an empty body")
        }
        return data
    }

    /// The task's result, written by its completion handler and read only
    /// after the semaphore says it has run.
    private final class Outcome: @unchecked Sendable {
        var data: Data?
        var status: Int?
        var error: Error?
    }
}
