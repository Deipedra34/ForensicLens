import Foundation
import ForensicLens
import ImageDecoding

/// `forensiclens-cli info <image>`: what ForensicLens makes of a file
/// before analyzing it -- its format, whether its pixels decode (and why
/// not), and for a JPEG how it was coded and at what quality. It's how to
/// find out why a JPEG got only metadata analysis, or whether it looks
/// like a camera original (baseline 4:2:0 at high quality, typically) or
/// went through other software.
enum InfoCommand {
    struct Info: Codable, Equatable {
        let path: String
        let fileSize: Int
        let format: String?
        let width: Int?
        let height: Int?
        let channels: Int?
        let pixelsDecoded: Bool
        /// Why the pixels weren't decoded, when they weren't.
        let pixelDecodingFailure: String?
        let hasExif: Bool
        /// The EXIF orientation (1...8), when the file has one.
        let exifOrientation: Int?
        let jpeg: JPEGInfo?
    }

    struct JPEGInfo: Codable, Equatable {
        /// "baseline" or "progressive"; `nil` when the frame header names a
        /// variant the decoder doesn't handle.
        let coding: String?
        /// "4:2:0" and the like, or the raw factors ("2x2,1x1,2x1").
        let chromaSubsampling: String?
        /// Estimated from the luminance quantization table.
        let quality: Int?
        /// Whether that table is exactly a standard IJG one.
        let standardQuantizationTable: Bool?
    }

    static func info(path: String, bytes: [UInt8], options: ImageData.LoadOptions) throws -> Info {
        let image = try ImageData.load(bytes, options: options)
        var jpeg: JPEGInfo?
        if image.format == .jpeg {
            let structure = try? JPEGDecoder.structure(bytes)
            let estimate = image.jpegQualityEstimate
            jpeg = JPEGInfo(
                coding: structure.map { $0.progressive ? "progressive" : "baseline" },
                chromaSubsampling: structure.map { $0.samplingFactors.count == 1 ? "grayscale" : ($0.chromaSubsampling ?? $0.samplingDescription) },
                quality: estimate?.quality,
                standardQuantizationTable: estimate?.isStandardTable
            )
        }
        return Info(
            path: path,
            fileSize: bytes.count,
            format: image.format?.displayName,
            width: image.pixels?.width,
            height: image.pixels?.height,
            channels: image.pixels?.channels,
            pixelsDecoded: image.pixels != nil,
            pixelDecodingFailure: image.pixelDecodingFailure,
            hasExif: ContainerMetadata.exifTIFF(in: bytes) != nil,
            exifOrientation: image.exifOrientation,
            jpeg: jpeg
        )
    }

    static func text(_ info: Info) -> String {
        var lines = ["File:        \(info.path) (\(info.fileSize) bytes)"]
        lines.append("Format:      \(info.format ?? "unknown")")
        if let width = info.width, let height = info.height, let channels = info.channels {
            lines.append("Pixels:      \(width) x \(height), \(channels == 1 ? "grayscale" : "\(channels) channels"), decoded: every analyzer runs")
        } else {
            lines.append("Pixels:      not decoded, so only metadata checks run: \(info.pixelDecodingFailure ?? "unknown reason")")
        }
        if let jpeg = info.jpeg {
            if let coding = jpeg.coding, let subsampling = jpeg.chromaSubsampling {
                lines.append("JPEG coding: \(coding), \(subsampling)")
            }
            if let quality = jpeg.quality {
                let table = jpeg.standardQuantizationTable == true ? "standard IJG table" : "non-standard table, nearest IJG quality"
                lines.append("Quality:     \(quality) (estimated from the quantization table; \(table))")
            }
        }
        var exif = info.hasExif ? "present" : "none"
        if let orientation = info.exifOrientation {
            exif += ", orientation \(orientation)" + (orientation == 1 ? " (upright as stored)" : " (viewers turn or flip it; analysis uses stored pixels)")
        }
        lines.append("EXIF:        \(exif)")
        return lines.joined(separator: "\n")
    }
}
