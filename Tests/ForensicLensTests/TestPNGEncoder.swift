@testable import ImageDecoding

/// Builds PNG files for tests, byte by byte: chunks with real CRCs around a
/// zlib stream of stored blocks. Any raw (already filtered) row data can be
/// wrapped this way without a real encoder, and any field can be broken on
/// purpose. Test-only; reference images come from libpng-compatible tools
/// instead (see Tests/DecoderFixtures).
enum TestPNGEncoder {
    static func bigEndian32(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let typeBytes = Array(type.utf8)
        return bigEndian32(data.count) + typeBytes + data + bigEndian32(Int(PNGChecksum.crc32(typeBytes + data)))
    }

    static func header(width: Int, height: Int, bitDepth: Int = 8, colorType: Int = 2, interlaced: Bool = false) -> [UInt8] {
        chunk("IHDR", bigEndian32(width) + bigEndian32(height) + [UInt8(bitDepth), UInt8(colorType), 0, 0, interlaced ? 1 : 0])
    }

    /// `raw` as a zlib stream of stored blocks.
    static func zlib(_ raw: [UInt8]) -> [UInt8] {
        var stream: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let length = min(65535, raw.count - start)
            let isFinal = start + length == raw.count
            stream += [isFinal ? 1 : 0, UInt8(length & 0xFF), UInt8(length >> 8), UInt8(~length & 0xFF), UInt8((~length >> 8) & 0xFF)]
            stream += raw[start..<(start + length)]
            start += length
        } while start < raw.count
        return stream + bigEndian32(Int(PNGChecksum.adler32(raw)))
    }

    /// A whole file: signature, `header`, the optional palette, `before`
    /// (extra chunks ahead of the image data), the image data split into
    /// IDAT chunks of at most `idatSize` bytes, then IEND.
    static func file(header: [UInt8], palette: [UInt8]? = nil, before: [[UInt8]] = [], raw: [UInt8], idatSize: Int = 1 << 20) -> [UInt8] {
        var bytes = PNGDecoder.signature + header
        if let palette { bytes += chunk("PLTE", palette) }
        for extra in before { bytes += extra }
        let stream = zlib(raw)
        var start = 0
        while start < stream.count {
            let end = min(stream.count, start + idatSize)
            bytes += chunk("IDAT", Array(stream[start..<end]))
            start = end
        }
        return bytes + chunk("IEND", [])
    }
}
