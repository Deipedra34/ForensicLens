/// Finds the `eXIf` chunk of a PNG file.
///
/// The chunk holds the EXIF block as TIFF data (some writers add the
/// JPEG-style `"Exif\0\0"` marker in front). The specification asks for it
/// ahead of the image data, but older writers put it after, so every chunk
/// up to `IEND` is searched. Like libpng, an ancillary chunk whose CRC
/// doesn't match is ignored rather than trusted.
enum PNGExifLocator {
    /// The payload of the first intact `eXIf` chunk, or `nil`.
    static func exifPayload(in data: [UInt8]) -> [UInt8]? {
        guard var chunks = try? PNGChunkReader(data) else { return nil }
        // A damaged chunk ends the walk: past it, chunk boundaries can't be trusted.
        while let chunk = try? chunks.next() {
            if chunk.type == PNGChunkReader.IEND { break }
            guard chunk.type == PNGChunkReader.eXIf, chunk.crcMatches else { continue }
            guard !chunk.data.isEmpty, chunk.data.count <= ContainerMetadata.maximumExifSize else { return nil }
            return Array(chunk.data)
        }
        return nil
    }
}
