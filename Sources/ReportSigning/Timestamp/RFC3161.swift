import Foundation

/// An RFC 3161 timestamp request: "please sign this hash with the time".
///
/// Only the hash is sent to the timestamp authority -- never the report,
/// the record, or the analyzed file.
public struct TimestampRequest: Equatable {
    /// The SHA-256 being timestamped (32 bytes).
    public let imprint: [UInt8]
    /// A random number the response must echo, tying it to this request.
    public let nonce: [UInt8]

    public init(imprint: [UInt8], nonce: [UInt8]) {
        self.imprint = imprint
        self.nonce = nonce
    }

    /// A request for `imprint` with a fresh random 8-byte nonce.
    public static func random(imprint: [UInt8]) -> TimestampRequest {
        var generator = SystemRandomNumberGenerator()
        let nonce = (0..<8).map { _ in UInt8.random(in: 0...255, using: &generator) }
        return TimestampRequest(imprint: imprint, nonce: nonce)
    }

    /// The SHA-256 AlgorithmIdentifier: OID 2.16.840.1.101.3.4.2.1, NULL parameters.
    static let sha256Algorithm = DER.sequence([DER.objectIdentifier([2, 16, 840, 1, 101, 3, 4, 2, 1]), DER.null])

    /// The DER `TimeStampReq`: version 1, the SHA-256 message imprint, the
    /// nonce, and certReq set so the token carries the authority's
    /// certificate (which verifying it with OpenSSL needs).
    public var der: [UInt8] {
        DER.sequence([
            DER.integer(1),
            DER.sequence([Self.sha256Algorithm, DER.octetString(imprint)]),
            DER.unsignedInteger(nonce),
            DER.boolean(true),
        ])
    }
}

/// What a timestamp authority answered.
public enum TimestampResponse: Equatable {
    /// Granted: the token, as DER (a CMS SignedData `ContentInfo`).
    case granted(token: [UInt8])
    /// Refused, with the status code and any text the authority gave.
    case rejected(status: Int, reason: String)

    /// Reads a DER `TimeStampResp`.
    ///
    /// - Throws: `SigningError.timestampFailed` for anything that isn't one.
    public static func parse(_ bytes: [UInt8]) throws -> TimestampResponse {
        do {
            let response = try DER.parse(bytes)
            let parts = try response.children()
            guard response.tag == DER.sequenceTag, let statusInfo = parts.first, statusInfo.tag == DER.sequenceTag else {
                throw DER.ParseError(reason: "not a TimeStampResp")
            }
            let statusParts = try statusInfo.children()
            guard let status = statusParts.first?.integerValue else {
                throw DER.ParseError(reason: "no status")
            }
            // 0: granted, 1: granted with modifications.
            if status == 0 || status == 1 {
                guard parts.count >= 2 else { throw DER.ParseError(reason: "granted without a token") }
                return .granted(token: parts[1].encoded)
            }
            var reason = ""
            if statusParts.count > 1, statusParts[1].tag == DER.sequenceTag {
                reason = try statusParts[1].children()
                    .filter { $0.tag == DER.utf8StringTag }
                    .map { String(decoding: $0.content, as: UTF8.self) }
                    .joined(separator: "; ")
            }
            return .rejected(status: status, reason: reason)
        } catch let error as SigningError {
            throw error
        } catch {
            throw SigningError.timestampFailed("the authority's response isn't a valid RFC 3161 response (\(error))")
        }
    }
}

/// What a timestamp token says, read from its `TSTInfo`.
///
/// This reads the token; it does not check the authority's signature on
/// it or the authority's certificate chain, which needs a full CMS and X.509
/// implementation. Use OpenSSL for that:
/// `openssl ts -verify -in report.custody.tsr -token_in -digest <imprint> -CAfile tsa-ca.pem`.
public struct TimestampToken: Equatable {
    /// The hash the authority timestamped.
    public let imprint: [UInt8]
    /// The time the authority put on it, as written ("20261213190000Z").
    public let generalizedTime: String

    /// Reads the `TSTInfo` inside a token (a CMS `ContentInfo`):
    /// ContentInfo -> [0] SignedData -> encapContentInfo -> [0] OCTET STRING -> TSTInfo.
    public init(der bytes: [UInt8]) throws {
        do {
            let contentInfo = try DER.parse(bytes)
            let contentParts = try contentInfo.children()
            guard contentParts.count >= 2, contentParts[1].tag == DER.contextTag(0) else { throw DER.ParseError(reason: "not a ContentInfo") }
            guard let signedData = try contentParts[1].children().first else { throw DER.ParseError(reason: "no SignedData") }
            let signedParts = try signedData.children()
            guard signedParts.count >= 3 else { throw DER.ParseError(reason: "SignedData too short") }
            let encapsulated = try signedParts[2].children()
            guard encapsulated.count >= 2, encapsulated[1].tag == DER.contextTag(0),
                  let octets = try encapsulated[1].children().first, octets.tag == DER.octetStringTag else {
                throw DER.ParseError(reason: "no encapsulated TSTInfo")
            }
            let info = try DER.parse(octets.content).children()
            // TSTInfo: version, policy, messageImprint, serialNumber, genTime, ...
            guard info.count >= 5 else { throw DER.ParseError(reason: "TSTInfo too short") }
            let messageImprint = try info[2].children()
            guard messageImprint.count == 2, messageImprint[1].tag == DER.octetStringTag else { throw DER.ParseError(reason: "no message imprint") }
            guard info[4].tag == DER.generalizedTimeTag else { throw DER.ParseError(reason: "no time") }
            imprint = messageImprint[1].content
            generalizedTime = String(decoding: info[4].content, as: UTF8.self)
        } catch {
            throw SigningError.timestampFailed("the timestamp token can't be read (\(error))")
        }
    }

    public init(imprint: [UInt8], generalizedTime: String) {
        self.imprint = imprint
        self.generalizedTime = generalizedTime
    }

    /// The token's time in ISO 8601 ("2026-12-13T19:00:00Z"), or as written
    /// if it isn't in the usual whole-second UTC form.
    public var isoTime: String {
        let text = generalizedTime
        guard text.count == 15, text.hasSuffix("Z") else { return text }
        let digits = Array(text)
        return "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))T\(String(digits[8..<10])):\(String(digits[10..<12])):\(String(digits[12..<14]))Z"
    }
}
