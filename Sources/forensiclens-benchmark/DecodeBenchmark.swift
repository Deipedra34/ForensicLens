import Foundation
import ImageDecoding

/// `forensiclens-benchmark decode <file> [--runs <n>]`: how long
/// `ImageDecoder` takes to decode one file.
///
/// The file is read once, then decoded `n` times (3 by default), and the
/// median is reported, so one slow run on a shared CI machine doesn't
/// decide the number. Only one decoded image is alive at a time, so the
/// process's peak memory -- which `scripts/benchmark/decode.sh` measures
/// from outside -- is the file plus one decode's working set.
enum DecodeBenchmark {
    static func run(_ arguments: [String]) throws -> Int32 {
        guard let path = arguments.first else {
            print("usage: forensiclens-benchmark decode <file> [--runs <n>]")
            return 64
        }
        var runs = 3
        if let flag = arguments.firstIndex(of: "--runs"), flag + 1 < arguments.count, let value = Int(arguments[flag + 1]), value > 0 {
            runs = value
        }

        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        let format = ImageFormat.detect(from: bytes)?.displayName ?? "unknown"
        var milliseconds: [Double] = []
        var size = (width: 0, height: 0)
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            let pixels = try ImageDecoder.decode(bytes)
            milliseconds.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            size = (pixels.width, pixels.height)
        }
        let median = milliseconds.sorted()[milliseconds.count / 2]
        let megapixels = Double(size.width * size.height) / 1_000_000
        print("\(URL(fileURLWithPath: path).lastPathComponent)\t\(format)\t\(size.width)x\(size.height)\t"
              + String(format: "%.1f MP\t%.0f ms (median of %d)", megapixels, median, runs))
        return 0
    }
}
