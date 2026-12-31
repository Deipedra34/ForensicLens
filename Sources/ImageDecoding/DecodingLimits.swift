/// Bounds the pure-Swift decoders check before they allocate or loop, so a
/// hostile or corrupt file is refused with an error rather than exhausting
/// memory or time.
///
/// The limits sit well above what cameras write: a 100-megapixel medium
/// format frame fits under the pixel cap, and encoders write about ten
/// progressive scans, not a hundred.
public enum DecodingLimits {
    /// Images with more pixels than this are refused (2^27, about 134
    /// megapixels: a 24-bit RGB copy is about 400 MB).
    public static let maximumPixelCount = 1 << 27

    /// Progressive JPEGs with more scans than this are refused. libjpeg's
    /// encoders write ten or so; each scan costs a pass over the whole
    /// image, so an unbounded count would let a small file take forever.
    public static let maximumJPEGScans = 100
}
