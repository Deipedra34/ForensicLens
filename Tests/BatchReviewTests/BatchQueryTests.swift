import Foundation
import Testing
@testable import BatchReview

/// Sorting and filtering, and reading both from request parameters.
@Suite struct BatchQueryTests {
    private let files: [BatchFile] = [
        .finished("photo 10.jpg", score: 20, fired: ["ela"]),
        .finished("Photo 2.jpg", score: 85, fired: ["ela", "clone"]),
        .finished("clip.mp4", kind: .video, score: 50, fired: ["gop"], notApplicable: ["ela"]),
        .finished("voice.wav", kind: .audio, score: nil),
        .failed("broken.bmp"),
        .example("waiting.jpg"),
    ]

    private func names(_ parameters: [String: String]) throws -> [String] {
        try BatchQuery(parameters: { parameters[$0] }).apply(to: .example(files)).map(\.name)
    }

    @Test func theMostSuspiciousComesFirstByDefault() throws {
        #expect(try names([:]) == ["Photo 2.jpg", "clip.mp4", "photo 10.jpg", "broken.bmp", "voice.wav", "waiting.jpg"])
    }

    @Test func filesWithoutAScoreStayLastInBothDirections() throws {
        #expect(try names(["order": "asc"]) == ["photo 10.jpg", "clip.mp4", "Photo 2.jpg", "broken.bmp", "voice.wav", "waiting.jpg"])
    }

    @Test func namesSortNaturally() throws {
        let ascending = ["broken.bmp", "clip.mp4", "Photo 2.jpg", "photo 10.jpg", "voice.wav", "waiting.jpg"]
        #expect(try names(["sort": "name", "order": "asc"]) == ascending)
        #expect(try names(["sort": "name", "order": "desc"]) == ascending.reversed())
    }

    @Test func statusSortsByProgress() throws {
        let sorted = try names(["sort": "status", "order": "asc"])
        #expect(sorted.first == "waiting.jpg")
        #expect(sorted.last == "broken.bmp")
        #expect(try names(["sort": "status", "order": "desc"]).first == "broken.bmp")
    }

    @Test func filters() throws {
        #expect(try names(["kind": "video"]) == ["clip.mp4"])
        #expect(try names(["minScore": "50"]) == ["Photo 2.jpg", "clip.mp4"])
        #expect(try names(["maxScore": "50"]) == ["clip.mp4", "photo 10.jpg"])
        #expect(try names(["minScore": "50", "maxScore": "50"]) == ["clip.mp4"])
        // "Not applicable" on the clip isn't firing.
        #expect(try names(["detector": "ela"]) == ["Photo 2.jpg", "photo 10.jpg"])
        #expect(try names(["detector": "ela", "minScore": "30", "kind": "image"]) == ["Photo 2.jpg"])
        #expect(try names(["detector": "nope"]).isEmpty)
    }

    @Test func emptyParametersAreDefaults() throws {
        #expect(try BatchQuery(parameters: { _ in "" }) == BatchQuery())
    }

    @Test(arguments: [
        ["sort": "size"], ["order": "up"], ["kind": "text"], ["minScore": "high"], ["minScore": "-1"],
        ["maxScore": "101"], ["maxScore": "nan"], ["minScore": "60", "maxScore": "40"],
    ])
    func badParametersAreErrors(parameters: [String: String]) {
        #expect(throws: BatchQueryError.self) { try BatchQuery(parameters: { parameters[$0] }) }
    }
}
