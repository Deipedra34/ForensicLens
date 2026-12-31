import ImageDecoding

extension ImageData {
    /// The EXIF `Orientation` tag (1...8), or `nil` when the file has none.
    ///
    /// Analyzers never apply it: decoded pixels stay in stored orientation,
    /// so every region an analyzer reports is in stored-pixel coordinates.
    /// It matters only where those regions are drawn over the image for a
    /// viewer, who sees the photo upright (see `HTMLReportGenerator`).
    public var exifOrientation: Int? {
        ExifReader.read(from: rawBytes)?.orientation
    }
}
