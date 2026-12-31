/// Decodes the scans of one JPEG frame and assembles the image.
///
/// A sequential frame whose first scan covers every component (what nearly
/// every encoder writes) is decoded straight into sample planes, block by
/// block. Otherwise -- components spread over several scans, or a
/// progressive frame -- each component's quantized coefficients are kept
/// until the last scan, and the inverse DCT runs once at the end, the way
/// libjpeg's buffered mode does.
///
/// A class, so the large buffers it owns are never copied between scans.
final class JPEGFrameDecoder {
    struct Component {
        let id: Int
        let horizontal: Int
        let vertical: Int
        let quantTable: Int
        /// Blocks per row and per column, padded to whole MCUs.
        let blocksPerLine: Int
        let blocksPerColumn: Int
        /// Samples that belong to the image (the rest is block padding).
        let sampleWidth: Int
        let sampleHeight: Int
    }

    let frame: JPEGDecoder.Frame
    let components: [Component]
    let scale: JPEGDecoder.Scale
    let output: JPEGDecoder.Output
    let maxHorizontal: Int
    let maxVertical: Int
    let mcusPerLine: Int
    let mcusPerColumn: Int
    /// Output samples per block side: 8, or 1 at `.eighth` scale.
    private let blockSide: Int

    private var prepared = false
    private var decodedDirectly = false
    /// Whether the three components are R, G and B rather than Y, Cb and Cr.
    private var rgbComponents = false
    /// Per component: whether the requested output uses it at all.
    private var needed: [Bool]
    /// Per component: whether a scan has delivered it (for a progressive
    /// frame, its first DC scan).
    private var scanned: [Bool]
    private var planes: [UnsafeMutablePointer<UInt8>?]
    private var planeStrides: [Int]
    private var coefficients: [UnsafeMutablePointer<Int16>?]
    /// Per component: its quantization table, latched when the component
    /// first appears in a scan, as libjpeg does (a later DQT may redefine
    /// the table for components still to come).
    private var quantTables: [UnsafeMutablePointer<Int>?]

    init(frame: JPEGDecoder.Frame, scale: JPEGDecoder.Scale, output: JPEGDecoder.Output) {
        self.frame = frame
        self.scale = scale
        self.output = output
        let maxHorizontal = frame.components.map(\.horizontal).max() ?? 1
        let maxVertical = frame.components.map(\.vertical).max() ?? 1
        let mcusPerLine = (frame.width + 8 * maxHorizontal - 1) / (8 * maxHorizontal)
        let mcusPerColumn = (frame.height + 8 * maxVertical - 1) / (8 * maxVertical)
        self.maxHorizontal = maxHorizontal
        self.maxVertical = maxVertical
        self.mcusPerLine = mcusPerLine
        self.mcusPerColumn = mcusPerColumn
        blockSide = scale == .full ? 8 : 1
        components = frame.components.map { component in
            Component(
                id: component.id,
                horizontal: component.horizontal,
                vertical: component.vertical,
                quantTable: component.quantTable,
                blocksPerLine: mcusPerLine * component.horizontal,
                blocksPerColumn: mcusPerColumn * component.vertical,
                sampleWidth: (frame.width * component.horizontal + maxHorizontal - 1) / maxHorizontal,
                sampleHeight: (frame.height * component.vertical + maxVertical - 1) / maxVertical
            )
        }
        let count = frame.components.count
        needed = Array(repeating: false, count: count)
        scanned = Array(repeating: false, count: count)
        planes = Array(repeating: nil, count: count)
        planeStrides = Array(repeating: 0, count: count)
        coefficients = Array(repeating: nil, count: count)
        quantTables = Array(repeating: nil, count: count)
    }

    deinit {
        for plane in planes { plane?.deallocate() }
        for buffer in coefficients { buffer?.deallocate() }
        for table in quantTables { table?.deallocate() }
    }

    private static func zeroed<T: FixedWidthInteger>(_ count: Int) -> UnsafeMutablePointer<T> {
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: max(count, 1))
        pointer.initialize(repeating: 0, count: max(count, 1))
        return pointer
    }

    /// Settles the color interpretation and allocates the buffers, at the
    /// first scan (by then every marker libjpeg consults has been seen).
    private func prepare(_ tables: JPEGDecoder.Tables, direct: Bool) {
        prepared = true
        decodedDirectly = direct
        rgbComponents = components.count == 3
            && JPEGColor.space(sawJFIF: tables.sawJFIF, adobeTransform: tables.adobeTransform, componentIDs: components.map(\.id)) == .rgb
        for (index, component) in components.enumerated() {
            needed[index] = output == .color || index == 0 || rgbComponents
            // How a progressive refinement scan is coded depends on the
            // coefficients so far, so even unused components keep theirs.
            if !direct && (needed[index] || frame.progressive) {
                coefficients[index] = Self.zeroed(component.blocksPerLine * component.blocksPerColumn * 64)
            }
            guard needed[index] else { continue }
            let stride = component.blocksPerLine * blockSide
            planes[index] = Self.zeroed(stride * component.blocksPerColumn * blockSide)
            planeStrides[index] = stride
        }
    }

    // MARK: - Scans

    /// What a scan codes.
    private enum Pass {
        /// Every coefficient of the block, in full (a sequential scan).
        case sequential
        /// The DC coefficient's high bits.
        case dcFirst
        /// One more bit of the DC coefficient.
        case dcRefine
        /// The high bits of a band of AC coefficients.
        case acFirst
        /// One more bit of a band of AC coefficients.
        case acRefine
        /// AC coefficients, which an eighth-scale decode never uses.
        case skipped
    }

    /// Which kind of scan `scan` is, after checking its parameters the way
    /// libjpeg does.
    private func classify(_ scan: JPEGDecoder.Scan) throws -> Pass {
        guard frame.progressive else {
            // libjpeg only warns about odd band or bit numbers in a
            // sequential scan, and decodes it as a sequential scan.
            return .sequential
        }
        if scan.spectralStart == 0 {
            guard scan.spectralEnd == 0 else { throw JPEGDecodingError.corrupt("progressive DC scan with AC coefficients") }
        } else {
            guard scan.spectralStart <= scan.spectralEnd, scan.spectralEnd <= 63, scan.components.count == 1 else {
                throw JPEGDecodingError.corrupt("bad progressive AC scan")
            }
        }
        guard scan.approximationLow <= 13,
              scan.approximationHigh == 0 || scan.approximationHigh == scan.approximationLow + 1
        else { throw JPEGDecodingError.corrupt("bad successive approximation") }
        if scan.spectralStart > 0 {
            if scale == .eighth { return .skipped }
            return scan.approximationHigh == 0 ? .acFirst : .acRefine
        }
        return scan.approximationHigh == 0 ? .dcFirst : .dcRefine
    }

    /// What one scan component's blocks are decoded with and stored into.
    private struct BlockTarget {
        let index: Int
        /// The tables the scan codes with (nil where it uses none).
        let dc: JPEGHuffmanTable?
        let ac: JPEGHuffmanTable?
        let horizontal: Int
        let vertical: Int
        let blocksPerLine: Int
        /// Where coefficients are kept (buffered mode), if anywhere.
        let coefficients: UnsafeMutablePointer<Int16>?
        /// Where samples go straight away (direct mode), if anywhere.
        let plane: UnsafeMutablePointer<UInt8>?
        let planeStride: Int
        let quant: UnsafeMutablePointer<Int>?
    }

    /// Decodes one scan's entropy-coded data, which `reader` starts at.
    func decodeScan(_ scan: JPEGDecoder.Scan, tables: JPEGDecoder.Tables, reader: inout JPEGBitReader) throws {
        let pass = try classify(scan)
        // The marker search that follows steps over the skipped data.
        if pass == .skipped { return }
        if !prepared {
            // Every block of every component is coded in some scan, in at
            // least one bit (its first DC code), so data too short for
            // that can't hold the image. Refusing it here keeps a few bytes
            // from claiming the buffers of a huge frame.
            let blocks = components.reduce(0) { $0 + ($1.sampleWidth + 7) / 8 * (($1.sampleHeight + 7) / 8) }
            guard blocks / 8 <= reader.remainingBytes else { throw JPEGDecodingError.truncated }
            prepare(tables, direct: pass == .sequential && scan.components.count == components.count)
        }

        var targets: [BlockTarget] = []
        for member in scan.components {
            let index = member.index
            guard !scanned[index] || frame.progressive else { throw JPEGDecodingError.corrupt("a component appears in more than one scan") }
            let component = components[index]
            if quantTables[index] == nil {
                guard let table = tables.quantTables[component.quantTable] else { throw JPEGDecodingError.corrupt("missing quantization table") }
                let latched: UnsafeMutablePointer<Int> = Self.zeroed(64)
                for k in 0..<64 { latched[k] = table[k] }
                quantTables[index] = latched
            }
            let usesDC = pass == .sequential || pass == .dcFirst
            let usesAC = pass == .sequential || pass == .acFirst || pass == .acRefine
            let dc = usesDC ? tables.dcTables[member.dcTable] : nil
            let ac = usesAC ? tables.acTables[member.acTable] : nil
            guard dc != nil || !usesDC, ac != nil || !usesAC else { throw JPEGDecodingError.corrupt("missing Huffman table") }
            targets.append(BlockTarget(
                index: index, dc: dc, ac: ac,
                horizontal: component.horizontal, vertical: component.vertical,
                blocksPerLine: component.blocksPerLine,
                coefficients: coefficients[index],
                plane: decodedDirectly ? planes[index] : nil,
                planeStride: planeStrides[index],
                quant: quantTables[index]
            ))
        }

        // Several components interleave in MCUs; a single one is coded
        // block by block, covering only the blocks that hold image samples.
        let interleaved = targets.count > 1
        let first = components[targets[0].index]
        let blocksAcross = interleaved ? mcusPerLine : (first.sampleWidth + 7) / 8
        let mcuCount = interleaved ? mcusPerLine * mcusPerColumn : blocksAcross * ((first.sampleHeight + 7) / 8)
        let restartInterval = tables.restartInterval

        let scratch: UnsafeMutablePointer<Int16> = Self.zeroed(64)
        defer { scratch.deallocate() }
        var predictors = [Int](repeating: 0, count: targets.count)
        // Blocks left in an end-of-band run (progressive AC scans).
        var endOfBandRun = 0

        for mcu in 0..<mcuCount {
            if restartInterval > 0, mcu > 0, mcu % restartInterval == 0 {
                try reader.consumeRestartMarker()
                for k in predictors.indices { predictors[k] = 0 }
                endOfBandRun = 0
            }
            let column = mcu % blocksAcross
            let row = mcu / blocksAcross
            if interleaved {
                for k in targets.indices {
                    let target = targets[k]
                    for y in 0..<target.vertical {
                        for x in 0..<target.horizontal {
                            try decodeBlock(pass, &reader, target, column: column * target.horizontal + x, row: row * target.vertical + y,
                                            predictor: &predictors[k], endOfBandRun: &endOfBandRun, scratch: scratch, scan: scan)
                        }
                    }
                }
            } else {
                try decodeBlock(pass, &reader, targets[0], column: column, row: row, predictor: &predictors[0],
                                endOfBandRun: &endOfBandRun, scratch: scratch, scan: scan)
            }
            // Huffman decoding reads ahead into zero padding; consuming
            // any of it means the scan was cut short.
            if reader.isPastEnd { throw JPEGDecodingError.truncated }
        }
        if pass == .sequential || pass == .dcFirst {
            for target in targets { scanned[target.index] = true }
        }
    }

    @inline(__always)
    private func decodeBlock(_ pass: Pass, _ reader: inout JPEGBitReader, _ target: BlockTarget, column: Int, row: Int,
                             predictor: inout Int, endOfBandRun: inout Int, scratch: UnsafeMutablePointer<Int16>,
                             scan: JPEGDecoder.Scan) throws {
        switch pass {
        case .sequential:
            try sequentialBlock(&reader, target, column: column, row: row, predictor: &predictor, scratch: scratch)
        case .skipped:
            return
        case .dcFirst, .dcRefine, .acFirst, .acRefine:
            // Progressive frames always buffer every component.
            guard let buffer = target.coefficients else { return }
            let block = buffer + (row * target.blocksPerLine + column) * 64
            switch pass {
            case .dcFirst:
                try dcFirstBlock(&reader, target, predictor: &predictor, shift: scan.approximationLow, block: block)
            case .dcRefine:
                if reader.bit() != 0 { block[0] |= Int16(truncatingIfNeeded: 1 << scan.approximationLow) }
            case .acFirst:
                try acFirstBlock(&reader, target, scan: scan, endOfBandRun: &endOfBandRun, block: block)
            default:
                try acRefineBlock(&reader, target, scan: scan, endOfBandRun: &endOfBandRun, block: block)
            }
        }
    }

    /// The high bits of a block's AC coefficients in the scan's band. An
    /// end-of-band code covers this block and, through its run length,
    /// the next ones too, which then have nothing coded at all.
    @inline(__always)
    private func acFirstBlock(_ reader: inout JPEGBitReader, _ target: BlockTarget, scan: JPEGDecoder.Scan, endOfBandRun: inout Int,
                              block: UnsafeMutablePointer<Int16>) throws {
        if endOfBandRun > 0 {
            endOfBandRun -= 1
            return
        }
        guard let ac = target.ac else { throw JPEGDecodingError.corrupt("missing Huffman table") }
        let end = scan.spectralEnd
        let shift = scan.approximationLow
        var k = scan.spectralStart
        while k <= end {
            let symbol = try reader.decode(ac)
            let run = symbol >> 4
            let size = symbol & 0x0F
            if size == 0 {
                if run < 15 {
                    endOfBandRun = (1 << run) - 1 + reader.bits(run)
                    break
                }
                k += 16
                continue
            }
            k += run
            guard k <= end else { throw JPEGDecodingError.corrupt("AC coefficients past the end of the band") }
            block[JPEGDecoder.zigzag[k]] = Int16(truncatingIfNeeded: reader.receiveExtend(size) * (1 << shift))
            k += 1
        }
    }

    /// One more bit of a block's AC coefficients in the scan's band
    /// (libjpeg's `decode_mcu_AC_refine`). Coefficients already nonzero
    /// get a correction bit each; codes place the coefficients that become
    /// nonzero at this bit, counting runs over the ones still zero.
    @inline(__always)
    private func acRefineBlock(_ reader: inout JPEGBitReader, _ target: BlockTarget, scan: JPEGDecoder.Scan, endOfBandRun: inout Int,
                               block: UnsafeMutablePointer<Int16>) throws {
        let end = scan.spectralEnd
        let plusOne = 1 << scan.approximationLow
        let minusOne = -1 << scan.approximationLow
        let zigzag = JPEGDecoder.zigzag

        /// Adds the correction bit to an already nonzero coefficient.
        @inline(__always) func refine(_ position: Int, _ reader: inout JPEGBitReader) {
            let value = Int(block[position])
            if reader.bit() != 0, value & plusOne == 0 {
                block[position] = Int16(truncatingIfNeeded: value + (value >= 0 ? plusOne : minusOne))
            }
        }

        var k = scan.spectralStart
        if endOfBandRun == 0 {
            guard let ac = target.ac else { throw JPEGDecodingError.corrupt("missing Huffman table") }
            while k <= end {
                let symbol = try reader.decode(ac)
                var run = symbol >> 4
                let size = symbol & 0x0F
                var value = 0
                if size != 0 {
                    guard size == 1 else { throw JPEGDecodingError.corrupt("bad refinement coefficient") }
                    value = reader.bit() != 0 ? plusOne : minusOne
                } else if run != 15 {
                    // End of band: this block's rest is corrections only.
                    endOfBandRun = (1 << run) + reader.bits(run)
                    break
                }
                // Skip `run` zero coefficients (correcting the nonzero ones
                // passed on the way), then place the new one, if any.
                while k <= end {
                    let position = zigzag[k]
                    if block[position] != 0 {
                        refine(position, &reader)
                    } else {
                        if run == 0 { break }
                        run -= 1
                    }
                    k += 1
                }
                if value != 0 {
                    guard k <= end else { throw JPEGDecodingError.corrupt("refinement past the end of the band") }
                    block[zigzag[k]] = Int16(truncatingIfNeeded: value)
                }
                k += 1
            }
        }
        if endOfBandRun > 0 {
            while k <= end {
                let position = zigzag[k]
                if block[position] != 0 { refine(position, &reader) }
                k += 1
            }
            endOfBandRun -= 1
        }
    }

    /// The high bits of a block's DC coefficient: a difference from the
    /// previous block's, scaled up by the bits still to come.
    @inline(__always)
    private func dcFirstBlock(_ reader: inout JPEGBitReader, _ target: BlockTarget, predictor: inout Int, shift: Int,
                              block: UnsafeMutablePointer<Int16>) throws {
        guard let dc = target.dc else { throw JPEGDecodingError.corrupt("missing Huffman table") }
        let size = try reader.decode(dc)
        guard size <= 11 else { throw JPEGDecodingError.corrupt("bad DC coefficient") }
        predictor += reader.receiveExtend(size)
        block[0] = Int16(truncatingIfNeeded: predictor << shift)
    }

    /// Decodes one block of a sequential scan: its DC difference and its
    /// run-length coded AC coefficients.
    @inline(__always)
    private func sequentialBlock(_ reader: inout JPEGBitReader, _ target: BlockTarget, column: Int, row: Int,
                                 predictor: inout Int, scratch: UnsafeMutablePointer<Int16>) throws {
        let block: UnsafeMutablePointer<Int16>
        if let buffer = target.coefficients {
            block = buffer + (row * target.blocksPerLine + column) * 64
        } else {
            block = scratch
            for i in 0..<64 { block[i] = 0 }
        }

        guard let dc = target.dc, let ac = target.ac else { throw JPEGDecodingError.corrupt("missing Huffman table") }
        let size = try reader.decode(dc)
        guard size <= 11 else { throw JPEGDecodingError.corrupt("bad DC coefficient") }
        predictor += reader.receiveExtend(size)
        block[0] = Int16(truncatingIfNeeded: predictor)

        var k = 1
        while k < 64 {
            let symbol = try reader.decode(ac)
            let run = symbol >> 4
            let size = symbol & 0x0F
            if size == 0 {
                if run == 15 { k += 16; continue }
                break
            }
            k += run
            guard k <= 63 else { throw JPEGDecodingError.corrupt("AC coefficients past the end of a block") }
            block[JPEGDecoder.zigzag[k]] = Int16(truncatingIfNeeded: reader.receiveExtend(size))
            k += 1
        }

        if let plane = target.plane, let quant = target.quant {
            store(block, quant: quant, plane: plane, stride: target.planeStride, column: column, row: row)
        }
    }

    /// Writes a block's samples: the inverse DCT, or at `.eighth` scale its
    /// mean, which is what libjpeg's 1x1 scaled transform computes.
    @inline(__always)
    private func store(_ block: UnsafePointer<Int16>, quant: UnsafePointer<Int>, plane: UnsafeMutablePointer<UInt8>,
                       stride: Int, column: Int, row: Int) {
        if blockSide == 8 {
            JPEGInverseDCT.transform(coefficients: block, quant: quant, output: plane + row * 8 * stride + column * 8, stride: stride)
        } else {
            // The DC coefficient is 8x the block mean (T.81's DCT scaling).
            plane[row * stride + column] = UInt8(clamping: ((Int(block[0]) * quant[0] + 4) >> 3) + 128)
        }
    }

    // MARK: - Output

    /// Finishes the image once the scans are done. `reachedEnd` says
    /// whether an end-of-image marker closed the data.
    func finish(reachedEnd: Bool) throws -> PixelBuffer {
        guard prepared else { throw reachedEnd ? JPEGDecodingError.corrupt("end of image before any scan") : JPEGDecodingError.truncated }
        guard scanned.allSatisfy({ $0 }) else {
            throw reachedEnd ? JPEGDecodingError.corrupt("a color component has no scan") : JPEGDecodingError.truncated
        }
        // Without an end-of-image marker there's no telling whether a
        // progressive image's remaining scans were lost.
        if frame.progressive && !reachedEnd { throw JPEGDecodingError.truncated }
        if !decodedDirectly { transformCoefficients() }
        return try assemble()
    }

    private func transformCoefficients() {
        for (index, component) in components.enumerated() {
            guard let buffer = coefficients[index], let plane = planes[index], let quant = quantTables[index] else { continue }
            for row in 0..<component.blocksPerColumn {
                for column in 0..<component.blocksPerLine {
                    store(buffer + (row * component.blocksPerLine + column) * 64, quant: quant, plane: plane,
                          stride: planeStrides[index], column: column, row: row)
                }
            }
            buffer.deallocate()
            coefficients[index] = nil
        }
    }

    private func assemble() throws -> PixelBuffer {
        let divisor = scale == .full ? 1 : 8
        let width = (frame.width + divisor - 1) / divisor
        let height = (frame.height + divisor - 1) / divisor

        /// Row `y` of `component`, upsampled to the full output width.
        func upsample(_ index: Int, _ y: Int, into destination: UnsafeMutablePointer<UInt8>) {
            guard let plane = planes[index] else { return }
            let component = components[index]
            JPEGUpsampling.row(y, plane: plane, stride: planeStrides[index],
                               sampleWidth: (component.sampleWidth + divisor - 1) / divisor,
                               sampleHeight: (component.sampleHeight + divisor - 1) / divisor,
                               factorX: maxHorizontal / component.horizontal, factorY: maxVertical / component.vertical,
                               width: width, output: destination)
        }

        if components.count == 1 || (output == .luminance && !rgbComponents) {
            var pixels = [UInt8](repeating: 0, count: width * height)
            pixels.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for y in 0..<height { upsample(0, y, into: base + y * width) }
            }
            return try PixelBuffer(width: width, height: height, channels: 1, pixels: pixels)
        }

        let rows = (0..<3).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: width) }
        defer { for row in rows { row.deallocate() } }
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        rgb.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for y in 0..<height {
                for component in 0..<3 { upsample(component, y, into: rows[component]) }
                let start = base + y * width * 3
                if rgbComponents {
                    for x in 0..<width {
                        start[3 * x] = rows[0][x]
                        start[3 * x + 1] = rows[1][x]
                        start[3 * x + 2] = rows[2][x]
                    }
                } else {
                    JPEGColor.convertYCbCr(y: rows[0], cb: rows[1], cr: rows[2], count: width, output: start)
                }
            }
        }
        let color = try PixelBuffer(width: width, height: height, channels: 3, pixels: rgb)
        guard output == .luminance else { return color }
        // Luminance of RGB-coded components (YCbCr ones returned Y above).
        var luma = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { luma[y * width + x] = color.luma(x: x, y: y) }
        }
        return try PixelBuffer(width: width, height: height, channels: 1, pixels: luma)
    }
}
