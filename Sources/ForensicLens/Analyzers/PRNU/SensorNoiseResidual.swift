import ImageDecoding

/// An image's sensor-noise residual -- the faint, camera-specific noise
/// PRNU analysis works with -- for code outside this module that needs to
/// compare noise between images, such as cross-frame consistency in video.
///
/// This is the same extraction `PRNUAnalyzer` uses, not a second copy of it:
/// the luminance plane, box-downsampled under the same working-resolution
/// cap, run through `PRNUResidualExtractor`'s wavelet-domain Wiener filter.
/// Residuals of the same size can be correlated with each other; frames from
/// one camera correlate positively, frames from different cameras near zero.
public struct SensorNoiseResidual: Sendable, Equatable {
    /// Size of the residual (the working resolution, after any downsampling).
    public let width: Int
    public let height: Int

    let plane: PRNUPlane

    /// The residual of `buffer`, at most `maximumWorkingDimension` pixels
    /// on its larger side (see `ForensicLensConfig.PRNUConfig`).
    public init(of buffer: PixelBuffer, maximumWorkingDimension: Int = ForensicLensConfig.PRNUConfig.default.maximumWorkingDimension) {
        let scale = PRNUAnalyzer.workingScale(width: buffer.width, height: buffer.height, maximumWorkingDimension: maximumWorkingDimension)
        let luma = PRNUPlane.luminance(of: buffer).downsampled(by: scale)
        let residual = PRNUResidualExtractor.residual(of: luma)
        self.plane = residual
        self.width = residual.width
        self.height = residual.height
    }

    /// Normalized cross-correlation with `other`, -1...1, or `nil` if the
    /// residuals differ in size or either has no measurable energy.
    public func correlation(with other: SensorNoiseResidual) -> Double? {
        guard width == other.width, height == other.height else { return nil }
        return PRNUCorrelation.normalizedCrossCorrelation(plane.values, other.plane.values)
    }

    /// Root-mean-square residual, in gray levels: about the strength of the
    /// image's noise. Near 0 for synthetic, flat, or heavily denoised images.
    public var rootMeanSquare: Double {
        guard !plane.values.isEmpty else { return 0 }
        let energy = plane.values.reduce(0) { $0 + $1 * $1 }
        return (energy / Double(plane.values.count)).squareRoot()
    }
}
