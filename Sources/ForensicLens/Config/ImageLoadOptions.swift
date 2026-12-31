import ImageDecoding

extension ForensicLensConfig {
    /// How input files are loaded under this config (its `decoding`
    /// section): pass it to `ImageData.load` wherever an image is read for
    /// analysis.
    public var imageLoadOptions: ImageData.LoadOptions {
        ImageData.LoadOptions(decodeJPEGPixels: decoding.jpegPixels)
    }
}
