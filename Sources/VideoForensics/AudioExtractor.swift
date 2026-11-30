import Foundation
import AudioForensics

/// A decoded audio track and what decoding it involved.
public struct AudioExtraction: Sendable, Equatable {
    public let signal: AudioSignal
    /// Whether only the first `maximumDuration` seconds were decoded.
    public let truncated: Bool
    /// What `ffmpeg` reported while decoding, if anything.
    public let decoderMessages: String
}

/// Decodes a file's audio track with `ffmpeg` -- the same executable, and
/// the same way of running it, as video frames -- so audio analysis adds no
/// second decoder and no audio library.
///
/// The track is mixed down to mono, resampled to at most
/// `maximumSampleRate`, and written as 32-bit float PCM to a pipe. Mixing
/// down loses nothing the checks need: a splice or a re-encode affects
/// every channel at once.
public struct AudioExtractor: Sendable {
    public let tools: FFmpegTools

    /// Higher rates are resampled down to this: 48 kHz keeps everything
    /// below 24 kHz, above what any lossy encoder keeps.
    public static let maximumSampleRate = 48_000

    public init(tools: FFmpegTools) {
        self.tools = tools
    }

    /// The rate a track recorded at `sampleRate` is analyzed at.
    public static func analysisRate(for sampleRate: Int) -> Int {
        min(max(1, sampleRate), maximumSampleRate)
    }

    /// The `ffmpeg` arguments that decode stream `streamIndex` of `input` to
    /// mono 32-bit float PCM at `sampleRate` on standard output, stopping
    /// after `maximumDuration` seconds when that's positive.
    static func arguments(input: String, streamIndex: Int, sampleRate: Int, maximumDuration: Double) -> [String] {
        var arguments = ["-v", "error", "-nostdin", "-i", input, "-map", "0:\(streamIndex)", "-vn", "-sn", "-dn",
                         "-ac", "1", "-ar", String(sampleRate)]
        if maximumDuration > 0 {
            arguments += ["-t", String(maximumDuration)]
        }
        return arguments + ["-acodec", "pcm_f32le", "-f", "f32le", "pipe:1"]
    }

    /// Decodes the audio stream `metadata` describes from the file at `path`.
    ///
    /// - Throws: `VideoForensicsError.decodeFailed` if `ffmpeg` fails
    ///   without producing any audio, and `.unsupportedAudio` if the stream
    ///   decodes to nothing.
    public func extract(path: String, metadata: AudioMetadata, maximumDuration: Double) throws -> AudioExtraction {
        let rate = Self.analysisRate(for: metadata.sampleRate)
        let arguments = Self.arguments(input: VideoProbe.inputArgument(path), streamIndex: metadata.streamIndex, sampleRate: rate, maximumDuration: maximumDuration)
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: arguments)
        let samples = Self.samples(fromFloat32LittleEndian: result.stdout)
        guard !samples.isEmpty else {
            if result.status != 0 {
                throw VideoForensicsError.decodeFailed("\(path): \(result.stderr.isEmpty ? "ffmpeg exited with status \(result.status) without producing audio" : result.stderr)")
            }
            throw VideoForensicsError.unsupportedAudio("\(path): the audio stream decoded to no samples")
        }
        var messages = result.stderr
        if result.status != 0, messages.isEmpty {
            messages = "ffmpeg exited with status \(result.status)"
        }
        let truncated = maximumDuration > 0 && (metadata.duration ?? 0) > maximumDuration + 0.5
        return AudioExtraction(signal: AudioSignal(samples: samples, sampleRate: rate), truncated: truncated, decoderMessages: messages)
    }

    /// Little-endian 32-bit floats, with anything non-finite (a corrupt
    /// frame decoded to garbage) replaced by silence and the rest clamped
    /// to full scale. A trailing partial sample is dropped.
    static func samples(fromFloat32LittleEndian data: Data) -> [Float] {
        let count = data.count / 4
        guard count > 0 else { return [] }
        var samples = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for index in 0..<count {
                let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
                let value = Float(bitPattern: bits)
                samples[index] = value.isFinite ? min(1, max(-1, value)) : 0
            }
        }
        return samples
    }
}

extension VideoProbe {
    /// Every packet of the audio stream `metadata` describes: sizes and
    /// timestamps from the container, nothing decoded.
    public func audioPackets(of path: String, metadata: AudioMetadata) throws -> [AudioPacket] {
        let result = try FFmpegTools.run(tools.ffprobe, arguments: [
            "-v", "error", "-select_streams", String(metadata.streamIndex),
            "-show_entries", "packet=pts_time,dts_time,duration_time,size,flags",
            "-of", "compact=p=0", "-i", Self.inputArgument(path),
        ])
        guard result.status == 0 else {
            throw VideoForensicsError.probeFailed("\(path): \(result.stderr.isEmpty ? "ffprobe exited with status \(result.status) listing audio packets" : result.stderr)")
        }
        return PacketRecord.parseCompact(String(decoding: result.stdout, as: UTF8.self)).map {
            AudioPacket(time: $0.pts ?? $0.dts, duration: $0.duration, size: $0.size)
        }
    }
}
