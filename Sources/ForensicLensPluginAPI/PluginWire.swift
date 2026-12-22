import Foundation

/// How requests and results cross the plugin boundary, as bytes.
///
/// A request is the 4-byte magic `FLP1`, a 4-byte little-endian header
/// length, a JSON header (detector, input kind, dimensions, metadata), and
/// the raw payload: pixel bytes for an image or frame, little-endian 32-bit
/// float samples for audio. A response is JSON: `{"finding": ...}` with a
/// finding in the same form as ForensicLens's own, or `{"error": "..."}`.
/// Both sides validate everything they read, so a malformed message is an
/// error, never a crash.
public enum PluginWire {
    public struct WireError: Error, Equatable, CustomStringConvertible {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
        public var description: String { reason }
    }

    static let magic: [UInt8] = Array("FLP1".utf8)
    /// Upper bounds that keep a corrupted message from asking for absurd allocations.
    static let maximumDimension = 100_000
    static let maximumHeaderLength = 1 << 20

    struct RequestHeader: Codable {
        let detector: String
        let kind: PluginInputKind
        let width: Int?
        let height: Int?
        let channels: Int?
        let sampleRate: Int?
        let sampleCount: Int?
        let metadata: [String: String]
    }

    // MARK: - Requests

    public static func encodeRequest(detector: String, input: PluginInput) throws -> [UInt8] {
        let header = RequestHeader(
            detector: detector, kind: input.kind,
            width: input.pixels?.width, height: input.pixels?.height, channels: input.pixels?.channels,
            sampleRate: input.audio?.sampleRate, sampleCount: input.audio?.samples.count,
            metadata: input.metadata
        )
        let headerBytes = [UInt8](try JSONEncoder().encode(header))
        var bytes = magic + littleEndian(UInt32(headerBytes.count)) + headerBytes
        if let pixels = input.pixels {
            bytes += pixels.bytes
        } else if let audio = input.audio {
            bytes.reserveCapacity(bytes.count + audio.samples.count * 4)
            for sample in audio.samples {
                bytes += littleEndian(sample.bitPattern)
            }
        }
        return bytes
    }

    public static func decodeRequest(_ bytes: [UInt8]) throws -> (detector: String, input: PluginInput) {
        guard bytes.count >= 8, Array(bytes[0..<4]) == magic else { throw WireError("not a plugin request") }
        let headerLength = Int(readUInt32(bytes, at: 4))
        guard headerLength <= maximumHeaderLength, bytes.count >= 8 + headerLength else { throw WireError("truncated request header") }
        let header: RequestHeader
        do {
            header = try JSONDecoder().decode(RequestHeader.self, from: Data(bytes[8..<(8 + headerLength)]))
        } catch {
            throw WireError("unreadable request header (\(error))")
        }
        let payload = Array(bytes[(8 + headerLength)...])

        switch header.kind {
        case .image, .video:
            guard let width = header.width, let height = header.height, let channels = header.channels,
                  (1...maximumDimension).contains(width), (1...maximumDimension).contains(height), (1...4).contains(channels) else {
                throw WireError("invalid image dimensions")
            }
            guard payload.count == width * height * channels else {
                throw WireError("expected \(width * height * channels) pixel bytes, got \(payload.count)")
            }
            let pixels = PluginPixels(width: width, height: height, channels: channels, bytes: payload)
            return (header.detector, PluginInput(kind: header.kind, pixels: pixels, metadata: header.metadata))
        case .audio:
            guard let sampleRate = header.sampleRate, let count = header.sampleCount, sampleRate > 0, count >= 0 else {
                throw WireError("invalid audio parameters")
            }
            guard payload.count == count * 4 else {
                throw WireError("expected \(count * 4) sample bytes, got \(payload.count)")
            }
            var samples = [Float](repeating: 0, count: count)
            for index in 0..<count {
                samples[index] = Float(bitPattern: readUInt32(payload, at: index * 4))
            }
            return (header.detector, PluginInput(kind: .audio, audio: PluginAudio(sampleRate: sampleRate, samples: samples), metadata: header.metadata))
        }
    }

    // MARK: - Responses

    /// What a detector returned: its finding, or why it couldn't produce one.
    public enum Response: Equatable, Sendable {
        case finding(PluginFinding)
        case failure(String)
    }

    struct ResponseBody: Codable {
        let finding: PluginFinding?
        let error: String?
    }

    public static func encodeResponse(_ response: Response) -> [UInt8] {
        let body: ResponseBody
        switch response {
        case .finding(let finding): body = ResponseBody(finding: finding, error: nil)
        case .failure(let message): body = ResponseBody(finding: nil, error: message)
        }
        if let data = try? JSONEncoder().encode(body) {
            return [UInt8](data)
        }
        return [UInt8]("{\"error\":\"the plugin's finding could not be encoded\"}".utf8)
    }

    public static func decodeResponse(_ bytes: [UInt8]) throws -> Response {
        let body: ResponseBody
        do {
            body = try JSONDecoder().decode(ResponseBody.self, from: Data(bytes))
        } catch {
            throw WireError("the plugin's response isn't valid (\(error))")
        }
        if let finding = body.finding { return .finding(finding) }
        if let error = body.error { return .failure(error) }
        throw WireError("the plugin's response has neither a finding nor an error")
    }

    // MARK: - Detector descriptions

    /// What a plugin library says it provides, checked against its manifest.
    public struct DetectorDescription: Codable, Equatable, Sendable {
        public let identifier: String
        public let inputKinds: [PluginInputKind]

        public init(identifier: String, inputKinds: [PluginInputKind]) {
            self.identifier = identifier
            self.inputKinds = inputKinds
        }
    }

    public static func encodeDescriptions(_ detectors: [any ForensicDetector]) -> [UInt8] {
        let descriptions = detectors.map { detector in
            DetectorDescription(identifier: detector.identifier, inputKinds: PluginInputKind.allCases.filter { detector.inputKinds.contains($0) })
        }
        return (try? JSONEncoder().encode(descriptions)).map { [UInt8]($0) } ?? [UInt8]("[]".utf8)
    }

    public static func decodeDescriptions(_ bytes: [UInt8]) throws -> [DetectorDescription] {
        do {
            return try JSONDecoder().decode([DetectorDescription].self, from: Data(bytes))
        } catch {
            throw WireError("the plugin's detector list isn't valid (\(error))")
        }
    }

    // MARK: - Integers

    static func littleEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in (0..<4).reversed() {
            value = (value << 8) | UInt32(bytes[offset + index])
        }
        return value
    }
}
