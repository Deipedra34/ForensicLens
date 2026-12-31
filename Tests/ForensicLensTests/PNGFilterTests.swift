import XCTest
@testable import ImageDecoding

/// PNG's five row filters, reversed in place.
final class PNGFilterTests: XCTestCase {
    /// The predictor of each filter type, straight from the PNG
    /// specification, for filtering test rows the way an encoder would.
    private func predictor(_ type: Int, left a: Int, up b: Int, upLeft c: Int) -> Int {
        switch type {
        case 1: return a
        case 2: return b
        case 3: return (a + b) / 2
        case 4:
            let p = a + b - c
            let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
            return pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
        default: return 0
        }
    }

    /// Filters `rows` (each `rowBytes` long) with the given types,
    /// prefixing each with its type byte.
    private func filter(_ rows: [[UInt8]], types: [Int], bytesPerPixel: Int) -> [UInt8] {
        var out: [UInt8] = []
        for (index, row) in rows.enumerated() {
            out.append(UInt8(types[index]))
            for i in row.indices {
                let a = i >= bytesPerPixel ? Int(row[i - bytesPerPixel]) : 0
                let b = index > 0 ? Int(rows[index - 1][i]) : 0
                let c = index > 0 && i >= bytesPerPixel ? Int(rows[index - 1][i - bytesPerPixel]) : 0
                out.append(UInt8(truncatingIfNeeded: Int(row[i]) - predictor(types[index], left: a, up: b, upLeft: c)))
            }
        }
        return out
    }

    private func unfilter(_ data: [UInt8], rows: Int, rowBytes: Int, bytesPerPixel: Int) throws -> [[UInt8]] {
        var data = data
        try data.withUnsafeMutableBufferPointer { buffer in
            try PNGFilter.unfilter(buffer.baseAddress!, rows: rows, rowBytes: rowBytes, bytesPerPixel: bytesPerPixel)
        }
        return (0..<rows).map { Array(data[($0 * (rowBytes + 1) + 1)..<(($0 + 1) * (rowBytes + 1))]) }
    }

    func testKnownValues() throws {
        // Two 1-byte-per-pixel rows of three pixels: Sub, then Paeth.
        let rows = try unfilter([1, 10, 5, 5, 4, 1, 2, 3], rows: 2, rowBytes: 3, bytesPerPixel: 1)
        XCTAssertEqual(rows[0], [10, 15, 20])
        // Paeth: x0 predicts from up (10); x1 from left/up/up-left 11/15/10
        // (p = 16, nearest is up = 15); x2 from 17/20/15 (p = 22, up = 20).
        XCTAssertEqual(rows[1], [11, 17, 23])
    }

    func testEveryFilterRoundTrips() throws {
        var generator = SystemRandomNumberGenerator()
        for bytesPerPixel in [1, 2, 3, 4, 6, 8] {
            let rowBytes = bytesPerPixel * 7
            let rows = (0..<6).map { _ in (0..<rowBytes).map { _ in UInt8.random(in: 0...255, using: &generator) } }
            // Each type on the first row (no row above) and on later rows.
            for types in [[0, 1, 2, 3, 4, 0], [1, 2, 3, 4, 1, 2], [2, 3, 4, 1, 4, 3], [3, 4, 0, 2, 2, 1], [4, 4, 4, 3, 3, 3]] {
                let filtered = filter(rows, types: types, bytesPerPixel: bytesPerPixel)
                XCTAssertEqual(try unfilter(filtered, rows: 6, rowBytes: rowBytes, bytesPerPixel: bytesPerPixel), rows,
                               "types \(types), \(bytesPerPixel) bytes per pixel")
            }
        }
    }

    func testRowsNarrowerThanAPixelStep() throws {
        // A one-pixel row of a sub-byte image: one byte, one byte per pixel.
        let rows: [[UInt8]] = [[0b1011_0000], [0b0110_0000]]
        for type in 0...4 {
            let filtered = filter(rows, types: [type, type], bytesPerPixel: 1)
            XCTAssertEqual(try unfilter(filtered, rows: 2, rowBytes: 1, bytesPerPixel: 1), rows, "type \(type)")
        }
    }

    func testUnknownFilterTypeIsCorrupt() {
        XCTAssertThrowsError(try unfilter([5, 1, 2, 3], rows: 1, rowBytes: 3, bytesPerPixel: 1)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("filter type 5"))
        }
    }
}
