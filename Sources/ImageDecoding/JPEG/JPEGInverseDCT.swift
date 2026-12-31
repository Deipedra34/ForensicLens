/// The 8x8 inverse DCT of libjpeg's default "islow" method (`jidctint.c`):
/// a separable integer transform with 13-bit fixed-point constants and two
/// extra bits of precision kept between the column and row passes.
///
/// Using the same arithmetic as libjpeg (and libjpeg-turbo, whose SIMD
/// versions match its C code) means decoded samples agree with what most
/// other software shows for the same file, rather than differing by a level
/// here and there as a floating-point transform's rounding would.
enum JPEGInverseDCT {
    private static let constBits = 13
    private static let pass1Bits = 2

    // FIX(x) = round(x * 2^13), as in jidctint.c.
    private static let fix0_298631336 = 2446
    private static let fix0_390180644 = 3196
    private static let fix0_541196100 = 4433
    private static let fix0_765366865 = 6270
    private static let fix0_899976223 = 7373
    private static let fix1_175875602 = 9633
    private static let fix1_501321110 = 12299
    private static let fix1_847759065 = 15137
    private static let fix1_961570560 = 16069
    private static let fix2_053119869 = 16819
    private static let fix2_562915447 = 20995
    private static let fix3_072711026 = 25172

    @inline(__always)
    private static func descale(_ value: Int, _ shift: Int) -> Int {
        (value + (1 << (shift - 1))) >> shift
    }

    /// Dequantizes `coefficients` (64, in natural row-major order) with
    /// `quant` and writes the block's 8x8 samples, level-shifted and clamped
    /// to 0...255, to `output`, whose rows are `stride` bytes apart.
    static func transform(coefficients: UnsafePointer<Int16>, quant: UnsafePointer<Int>, output: UnsafeMutablePointer<UInt8>, stride: Int) {
        withUnsafeTemporaryAllocation(of: Int.self, capacity: 64) { workspace in
            // Pass 1: columns, results scaled up by 2^pass1Bits.
            for column in 0..<8 {
                @inline(__always) func input(_ row: Int) -> Int {
                    Int(coefficients[row * 8 + column]) * quant[row * 8 + column]
                }
                if coefficients[8 + column] == 0, coefficients[16 + column] == 0, coefficients[24 + column] == 0,
                   coefficients[32 + column] == 0, coefficients[40 + column] == 0, coefficients[48 + column] == 0,
                   coefficients[56 + column] == 0 {
                    let dc = input(0) << pass1Bits
                    for row in 0..<8 { workspace[row * 8 + column] = dc }
                    continue
                }
                let (o0, o1, o2, o3, o4, o5, o6, o7) = butterfly(input(0), input(1), input(2), input(3), input(4), input(5), input(6), input(7))
                let shift = constBits - pass1Bits
                workspace[column] = descale(o0, shift)
                workspace[8 + column] = descale(o1, shift)
                workspace[16 + column] = descale(o2, shift)
                workspace[24 + column] = descale(o3, shift)
                workspace[32 + column] = descale(o4, shift)
                workspace[40 + column] = descale(o5, shift)
                workspace[48 + column] = descale(o6, shift)
                workspace[56 + column] = descale(o7, shift)
            }

            // Pass 2: rows, removing the pass-1 scaling and the transform's
            // factor of 8, then undoing the level shift.
            for row in 0..<8 {
                let w = row * 8
                let out = output + row * stride
                if workspace[w + 1] == 0, workspace[w + 2] == 0, workspace[w + 3] == 0, workspace[w + 4] == 0,
                   workspace[w + 5] == 0, workspace[w + 6] == 0, workspace[w + 7] == 0 {
                    let value = UInt8(clamping: descale(workspace[w], pass1Bits + 3) + 128)
                    for x in 0..<8 { out[x] = value }
                    continue
                }
                let (o0, o1, o2, o3, o4, o5, o6, o7) = butterfly(
                    workspace[w], workspace[w + 1], workspace[w + 2], workspace[w + 3],
                    workspace[w + 4], workspace[w + 5], workspace[w + 6], workspace[w + 7]
                )
                let shift = constBits + pass1Bits + 3
                out[0] = UInt8(clamping: descale(o0, shift) + 128)
                out[1] = UInt8(clamping: descale(o1, shift) + 128)
                out[2] = UInt8(clamping: descale(o2, shift) + 128)
                out[3] = UInt8(clamping: descale(o3, shift) + 128)
                out[4] = UInt8(clamping: descale(o4, shift) + 128)
                out[5] = UInt8(clamping: descale(o5, shift) + 128)
                out[6] = UInt8(clamping: descale(o6, shift) + 128)
                out[7] = UInt8(clamping: descale(o7, shift) + 128)
            }
        }
    }

    /// One 8-point 1-D inverse DCT (the even/odd decomposition of
    /// jidctint.c), returning its outputs before descaling.
    @inline(__always)
    private static func butterfly(_ c0: Int, _ c1: Int, _ c2: Int, _ c3: Int, _ c4: Int, _ c5: Int, _ c6: Int, _ c7: Int)
        -> (Int, Int, Int, Int, Int, Int, Int, Int) {
        // Even part.
        let z1 = (c2 + c6) * fix0_541196100
        let tmp2 = z1 - c6 * fix1_847759065
        let tmp3 = z1 + c2 * fix0_765366865
        let tmp0 = (c0 + c4) << constBits
        let tmp1 = (c0 - c4) << constBits
        let tmp10 = tmp0 + tmp3
        let tmp13 = tmp0 - tmp3
        let tmp11 = tmp1 + tmp2
        let tmp12 = tmp1 - tmp2

        // Odd part.
        let sum1 = c7 + c1
        let sum2 = c5 + c3
        let sum3 = c7 + c3
        let sum4 = c5 + c1
        let z5 = (sum3 + sum4) * fix1_175875602
        let a1 = -sum1 * fix0_899976223
        let a2 = -sum2 * fix2_562915447
        let a3 = -sum3 * fix1_961570560 + z5
        let a4 = -sum4 * fix0_390180644 + z5
        let t0 = c7 * fix0_298631336 + a1 + a3
        let t1 = c5 * fix2_053119869 + a2 + a4
        let t2 = c3 * fix3_072711026 + a2 + a3
        let t3 = c1 * fix1_501321110 + a1 + a4

        return (tmp10 + t3, tmp11 + t2, tmp12 + t1, tmp13 + t0, tmp13 - t0, tmp12 - t1, tmp11 - t2, tmp10 - t3)
    }
}
