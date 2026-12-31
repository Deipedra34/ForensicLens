/// Estimates the quality setting a JPEG was saved at from its luminance
/// quantization table.
///
/// Most encoders (libjpeg and everything built on it, so most cameras'
/// software, phones, editors and web tools) scale the example luminance
/// table from the JPEG standard (T.81 Annex K) by the IJG quality formula.
/// The estimate is the quality 1...100 whose scaled table is closest to
/// the file's, by the sum of absolute differences; `isStandardTable` says
/// whether it matched exactly. Encoders with their own tables (some
/// cameras, Photoshop's 0-12 scale) get the nearest IJG quality, which is
/// only a rough guide to how strongly the image was compressed.
public enum JPEGQuality {
    public struct Estimate: Equatable, Sendable {
        /// The IJG quality, 1...100, whose luminance table is nearest.
        public let quality: Int
        /// Whether the file's luminance table is exactly that IJG table.
        public let isStandardTable: Bool
    }

    /// T.81 Annex K's example luminance table, in natural (row-major) order.
    static let standardLuminanceTable: [Int] = [
        16, 11, 10, 16, 24, 40, 51, 61,
        12, 12, 14, 19, 26, 58, 60, 55,
        14, 13, 16, 24, 40, 57, 69, 56,
        14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77,
        24, 35, 55, 64, 81, 104, 113, 92,
        49, 64, 78, 87, 103, 121, 120, 101,
        72, 92, 95, 98, 112, 100, 103, 99
    ]

    /// Zigzag position -> natural position.
    static let zigzag: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
        12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
        58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
    ]

    /// The luminance table libjpeg writes for `quality` (`jpeg_set_quality`
    /// with `force_baseline`), in natural order.
    static func ijgTable(quality: Int) -> [Int] {
        let quality = min(100, max(1, quality))
        let scale = quality < 50 ? 5000 / quality : 200 - 2 * quality
        return standardLuminanceTable.map { min(255, max(1, ($0 * scale + 50) / 100)) }
    }

    /// The estimate for the JPEG in `bytes`, or `nil` if it isn't a JPEG or
    /// has no table 0 before its first scan.
    public static func estimate(in bytes: [UInt8]) -> Estimate? {
        guard let table = luminanceTable(in: bytes) else { return nil }
        return estimate(forLuminanceTable: table)
    }

    /// The estimate for a luminance table given in natural order.
    static func estimate(forLuminanceTable table: [Int]) -> Estimate? {
        guard table.count == 64 else { return nil }
        var best = (difference: Int.max, quality: 0)
        for quality in 1...100 {
            let candidate = ijgTable(quality: quality)
            var difference = 0
            for i in 0..<64 { difference += abs(candidate[i] - table[i]) }
            // Ties go to the higher quality: at the top of the range
            // several qualities clamp to the same all-ones table.
            if difference <= best.difference { best = (difference, quality) }
        }
        return Estimate(quality: best.quality, isStandardTable: best.difference == 0)
    }

    /// Quantization table 0, in natural order, from the DQT segments before
    /// the first SOS. Every read is bounds-checked; a malformed header
    /// gives `nil`.
    static func luminanceTable(in bytes: [UInt8]) -> [Int]? {
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var offset = 2
        while offset + 4 <= bytes.count {
            guard bytes[offset] == 0xFF else { return nil }
            let marker = bytes[offset + 1]
            if marker == 0xFF { offset += 1; continue }
            if marker == 0x01 || (0xD0...0xD8).contains(marker) { offset += 2; continue }
            if marker == 0xDA || marker == 0xD9 { return nil }
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2, offset + 2 + length <= bytes.count else { return nil }
            if marker == 0xDB {
                var position = offset + 4
                let end = offset + 2 + length
                while position < end {
                    let precision = bytes[position] >> 4
                    let id = bytes[position] & 0x0F
                    position += 1
                    let size = precision == 0 ? 64 : 128
                    guard precision <= 1, position + size <= end else { return nil }
                    if id == 0 {
                        var table = [Int](repeating: 0, count: 64)
                        for k in 0..<64 {
                            let value = precision == 0
                                ? Int(bytes[position + k])
                                : Int(bytes[position + 2 * k]) << 8 | Int(bytes[position + 2 * k + 1])
                            table[zigzag[k]] = value
                        }
                        return table
                    }
                    position += size
                }
            }
            offset += 2 + length
        }
        return nil
    }
}

extension ImageData {
    /// The quality estimate for a JPEG's luminance table (see
    /// `JPEGQuality`), whether or not its pixels were decoded; `nil` for
    /// other formats.
    public var jpegQualityEstimate: JPEGQuality.Estimate? {
        format == .jpeg ? JPEGQuality.estimate(in: rawBytes) : nil
    }
}
