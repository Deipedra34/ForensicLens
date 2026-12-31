/// Decodes the scans of one JPEG frame and assembles the image.
///
/// A sequential frame whose first scan covers every component (what nearly
/// every encoder writes) is decoded straight into sample planes, block by
/// block. Otherwise -- components spread over several scans -- each
/// component's quantized coefficients are kept until the last scan, and the
/// inverse DCT runs once at the end, the way libjpeg's buffered mode does.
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
    /// Per component: whether a scan has delivered it.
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
            guard needed[index] else { continue }
            let stride = component.blocksPerLine * blockSide
            planes[index] = Self.zeroed(stride * component.blocksPerColumn * blockSide)
            planeStrides[index] = stride
            if !direct {
                coefficients[index] = Self.zeroed(component.blocksPerLine * component.blocksPerColumn * 64)
            }
        }
    }

    // MARK: - Scans

    /// What one scan component's blocks are decoded with and stored into.
    private struct BlockTarget {
        let index: Int
        let dc: JPEGHuffmanTable
        let ac: JPEGHuffmanTable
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
        if !prepared { prepare(tables, direct: scan.components.count == components.count) }

        var targets: [BlockTarget] = []
        for member in scan.components {
            let index = member.index
            guard !scanned[index] else { throw JPEGDecodingError.corrupt("a component appears in more than one scan") }
            let component = components[index]
            if quantTables[index] == nil {
                guard let table = tables.quantTables[component.quantTable] else { throw JPEGDecodingError.corrupt("missing quantization table") }
                let latched: UnsafeMutablePointer<Int> = Self.zeroed(64)
                for k in 0..<64 { latched[k] = table[k] }
                quantTables[index] = latched
            }
            guard let dc = tables.dcTables[member.dcTable], let ac = tables.acTables[member.acTable] else {
                throw JPEGDecodingError.corrupt("missing Huffman table")
            }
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

        for mcu in 0..<mcuCount {
            if restartInterval > 0, mcu > 0, mcu % restartInterval == 0 {
                try reader.consumeRestartMarker()
                for k in predictors.indices { predictors[k] = 0 }
            }
            let column = mcu % blocksAcross
            let row = mcu / blocksAcross
            if interleaved {
                for k in targets.indices {
                    let target = targets[k]
                    for y in 0..<target.vertical {
                        for x in 0..<target.horizontal {
                            try sequentialBlock(&reader, target, column: column * target.horizontal + x, row: row * target.vertical + y,
                                                predictor: &predictors[k], scratch: scratch)
                        }
                    }
                }
            } else {
                try sequentialBlock(&reader, targets[0], column: column, row: row, predictor: &predictors[0], scratch: scratch)
            }
            // Huffman decoding reads ahead into zero padding; consuming
            // any of it means the scan was cut short.
            if reader.isPastEnd { throw JPEGDecodingError.truncated }
        }
        for target in targets { scanned[target.index] = true }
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

        let size = try reader.decode(target.dc)
        guard size <= 11 else { throw JPEGDecodingError.corrupt("bad DC coefficient") }
        predictor += reader.receiveExtend(size)
        block[0] = Int16(truncatingIfNeeded: predictor)

        var k = 1
        while k < 64 {
            let symbol = try reader.decode(target.ac)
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
