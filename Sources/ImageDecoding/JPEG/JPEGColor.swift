/// How a three-component JPEG's samples are turned into RGB.
enum JPEGColor {
    enum Space: Equatable {
        case ycbcr
        case rgb
    }

    /// What a three-component JPEG holds, by libjpeg's rules
    /// (`default_decompress_parms` in jdapimin.c): a JFIF marker means
    /// YCbCr; otherwise an Adobe marker decides (transform 0 is RGB,
    /// anything else YCbCr); otherwise components named 'R', 'G', 'B' are
    /// RGB, and anything else is YCbCr.
    static func space(sawJFIF: Bool, adobeTransform: Int?, componentIDs: [Int]) -> Space {
        if sawJFIF { return .ycbcr }
        if let adobeTransform { return adobeTransform == 0 ? .rgb : .ycbcr }
        return componentIDs == [0x52, 0x47, 0x42] ? .rgb : .ycbcr
    }

    // The fixed-point YCbCr -> RGB tables of libjpeg's jdcolor.c: 16
    // fractional bits, indexed by the Cb or Cr sample.
    private static let scaleBits = 16
    private static let oneHalf = 1 << 15
    private static func fix(_ value: Double) -> Int { Int(value * 65536 + 0.5) }

    private static let crToR: [Int] = (0..<256).map { (fix(1.40200) * ($0 - 128) + oneHalf) >> scaleBits }
    private static let cbToB: [Int] = (0..<256).map { (fix(1.77200) * ($0 - 128) + oneHalf) >> scaleBits }
    private static let crToG: [Int] = (0..<256).map { -fix(0.71414) * ($0 - 128) }
    private static let cbToG: [Int] = (0..<256).map { -fix(0.34414) * ($0 - 128) + oneHalf }

    /// Converts `count` pixels from the Y, Cb and Cr rows to interleaved RGB
    /// in `output`.
    static func convertYCbCr(y: UnsafePointer<UInt8>, cb: UnsafePointer<UInt8>, cr: UnsafePointer<UInt8>, count: Int, output: UnsafeMutablePointer<UInt8>) {
        crToR.withUnsafeBufferPointer { crToR in
            cbToB.withUnsafeBufferPointer { cbToB in
                crToG.withUnsafeBufferPointer { crToG in
                    cbToG.withUnsafeBufferPointer { cbToG in
                        for i in 0..<count {
                            let luma = Int(y[i])
                            let blue = Int(cb[i])
                            let red = Int(cr[i])
                            output[3 * i] = UInt8(clamping: luma + crToR[red])
                            output[3 * i + 1] = UInt8(clamping: luma + ((cbToG[blue] + crToG[red]) >> scaleBits))
                            output[3 * i + 2] = UInt8(clamping: luma + cbToB[blue])
                        }
                    }
                }
            }
        }
    }
}
