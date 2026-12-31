/// Scales subsampled chroma back up to the full image size, the way
/// libjpeg-turbo does by default (`jdsample.c` with fancy upsampling on).
///
/// Halved dimensions -- 4:2:2 (h2v1), 4:4:0 (h1v2) and 4:2:0 (h2v2) -- are
/// interpolated with libjpeg's triangle filters: each output sample is 3/4
/// of the nearest input sample plus 1/4 of the next nearest, with the same
/// alternating rounding biases, and image edges replicated. Every other
/// integral ratio (4:1:1, say) repeats each sample, as libjpeg does too.
/// Planes only two samples wide or less are repeated rather than filtered,
/// again like libjpeg.
enum JPEGUpsampling {
    /// Writes row `y` of the upsampled component to `output` (`width`
    /// samples).
    ///
    /// - Parameters:
    ///   - plane: The component's decoded samples, rows `stride` apart.
    ///   - sampleWidth: Columns of `plane` that belong to the image (the
    ///     rest is block padding).
    ///   - sampleHeight: Rows of `plane` that belong to the image.
    ///   - factorX: How many output columns each sample covers.
    ///   - factorY: How many output rows each sample covers.
    static func row(_ y: Int, plane: UnsafePointer<UInt8>, stride: Int, sampleWidth: Int, sampleHeight: Int,
                    factorX: Int, factorY: Int, width: Int, output: UnsafeMutablePointer<UInt8>) {
        @inline(__always) func source(_ row: Int) -> UnsafePointer<UInt8> {
            plane + min(max(row, 0), sampleHeight - 1) * stride
        }
        @inline(__always) func put(_ index: Int, _ value: Int) {
            if index < width { output[index] = UInt8(truncatingIfNeeded: value) }
        }
        let count = sampleWidth

        switch (factorX, factorY) {
        case (1, 1):
            let input = source(y)
            for x in 0..<width { output[x] = input[x] }

        case (2, 1) where count > 2:
            let input = source(y)
            put(0, Int(input[0]))
            put(1, (Int(input[0]) * 3 + Int(input[1]) + 2) >> 2)
            for i in 1..<(count - 1) {
                let center = Int(input[i]) * 3
                put(2 * i, (center + Int(input[i - 1]) + 1) >> 2)
                put(2 * i + 1, (center + Int(input[i + 1]) + 2) >> 2)
            }
            put(2 * count - 2, (Int(input[count - 1]) * 3 + Int(input[count - 2]) + 1) >> 2)
            put(2 * count - 1, Int(input[count - 1]))

        case (1, 2):
            let near = source(y / 2)
            let upper = y % 2 == 0
            let far = source(upper ? y / 2 - 1 : y / 2 + 1)
            let bias = upper ? 1 : 2
            for x in 0..<min(width, count) {
                output[x] = UInt8(truncatingIfNeeded: (Int(near[x]) * 3 + Int(far[x]) + bias) >> 2)
            }

        case (2, 2) where count > 2:
            let near = source(y / 2)
            let far = source(y % 2 == 0 ? y / 2 - 1 : y / 2 + 1)
            @inline(__always) func columnSum(_ i: Int) -> Int { Int(near[i]) * 3 + Int(far[i]) }
            var this = columnSum(0)
            var next = columnSum(1)
            put(0, (this * 4 + 8) >> 4)
            put(1, (this * 3 + next + 7) >> 4)
            var last = this
            this = next
            for i in 1..<(count - 1) {
                next = columnSum(i + 1)
                put(2 * i, (this * 3 + last + 8) >> 4)
                put(2 * i + 1, (this * 3 + next + 7) >> 4)
                last = this
                this = next
            }
            put(2 * count - 2, (this * 3 + last + 8) >> 4)
            put(2 * count - 1, (this * 4 + 7) >> 4)

        default:
            let input = source(y / factorY)
            for x in 0..<width {
                output[x] = input[min(x / factorX, count - 1)]
            }
        }
    }
}
