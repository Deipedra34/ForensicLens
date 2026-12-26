import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// A batch with a real video and a real recording next to an image. Needs
/// FFmpeg on the same terms as `AsyncVideoEndToEndTests`.
@Suite struct BatchMediaEndToEndTests {
    @Test(.enabled(if: AsyncVideoEndToEndTests.shouldRun, "FFmpeg isn't installed"))
    func everyKindOfFileGetsAScoreAndATimeline() async throws {
        let ffmpeg = try #require(AsyncVideoEndToEndTests.ffmpeg, "FFmpeg is required (FORENSICLENS_REQUIRE_FFMPEG=1) but wasn't found")
        let video = try AsyncVideoEndToEndTests.encodeVideo(with: ffmpeg)

        try await withServer { client, _ in
            let id = try await client.createBatch()
            try await client.addFile("a.ppm", TestFiles.smallImage(), to: id)
            let clip = try await client.addFile("b.mp4", video, to: id)
            let voice = try await client.addFile("c.wav", Self.recording(), to: id)

            let batch = try await client.waitForBatch(id, query: "sort=name&order=asc", timeout: 300)
            #expect(batch.files.map(\.kind) == [.image, .video, .audio])
            for file in batch.files {
                #expect(file.status == .complete, "\(file.name): \(file.error?.message ?? "")")
                #expect(file.summary?.detectors.isEmpty == false)
                // Every detector has its plain-language name, not a generic one.
                #expect(file.summary?.detectors.allSatisfy { $0.name.hasPrefix("the ") } == true, "\(file.name)")
            }
            for file in [clip, voice] {
                let report = try await client.sendRequest(.GET, "batches/\(id)/files/\(file.id)/report")
                let object = try #require(try JSONSerialization.jsonObject(with: Data(buffer: report.body)) as? [String: Any])
                let timeline = try #require(object["timeline"] as? [String: Any])
                #expect((timeline["duration"] as? Double ?? 0) > 1)
            }
        }
    }

    /// Three seconds of a tone with noise, 16-bit mono at 16 kHz.
    static func recording() -> [UInt8] {
        let rate = 16_000
        let count = 3 * rate
        func little(_ value: Int, bytes: Int) -> [UInt8] {
            (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        }
        var file = Array("RIFF".utf8)
        file += little(36 + 2 * count, bytes: 4)
        file += Array("WAVEfmt ".utf8)
        file += little(16, bytes: 4)
        file += little(1, bytes: 2)
        file += little(1, bytes: 2)
        file += little(rate, bytes: 4)
        file += little(2 * rate, bytes: 4)
        file += little(2, bytes: 2)
        file += little(16, bytes: 2)
        file += Array("data".utf8)
        file += little(2 * count, bytes: 4)
        var state: UInt64 = 5
        for index in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let tone = 6000 * sin(2 * Double.pi * 220 * Double(index) / Double(rate))
            let noise = Double(state >> 56) - 128
            file += little(Int(tone + noise), bytes: 2)
        }
        return file
    }
}
