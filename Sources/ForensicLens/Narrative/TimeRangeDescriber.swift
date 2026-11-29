/// Describes stretches of a video in plain words, keeping the frame numbers
/// in parentheses for anyone who wants to find them.
public enum TimeRangeDescriber {
    /// "from 12.0 s to 18.5 s (frames 360-554)", or "at 4.2 s (frame 126)"
    /// for a range shorter than a tenth of a second.
    public static func describe(_ range: TimeRange) -> String {
        let frames: String
        switch (range.firstFrame, range.lastFrame) {
        case let (first?, last?) where first == last:
            frames = " (frame \(first))"
        case let (first?, last?):
            frames = " (frames \(first)-\(last))"
        default:
            frames = ""
        }
        if range.duration < 0.1 {
            return "at \(timestamp(range.start))\(frames)"
        }
        return "from \(timestamp(range.start)) to \(timestamp(range.end))\(frames)"
    }

    /// Up to `limit` ranges, described and joined, noting how many more
    /// there are beyond that.
    public static func list(_ ranges: [TimeRange], limit: Int = 3) -> String {
        let shown = ranges.prefix(max(1, limit)).map(describe)
        let remaining = ranges.count - shown.count
        var parts = shown
        if remaining > 0 {
            parts.append("\(remaining) more \(remaining == 1 ? "stretch" : "stretches")")
        }
        return RegionDescriber.joined(parts)
    }

    /// `seconds` as "4.2 s" under a minute, "1:02.5" from a minute on.
    public static func timestamp(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        let wholeSeconds = tenths / 10
        let fraction = tenths % 10
        guard wholeSeconds >= 60 else {
            return "\(wholeSeconds).\(fraction) s"
        }
        let minutes = wholeSeconds / 60
        let remainder = wholeSeconds % 60
        return "\(minutes):\(remainder < 10 ? "0" : "")\(remainder).\(fraction)"
    }

    /// `ranges` with overlapping or touching ones merged, in order of first
    /// appearance: consecutive flagged frames read as one stretch.
    public static func merged(_ ranges: [TimeRange]) -> [TimeRange] {
        var result: [TimeRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, range.start <= last.end {
                result[result.count - 1] = TimeRange.spanning([last, range]) ?? last
            } else {
                result.append(range)
            }
        }
        return result
    }
}

/// What a narrative is about: a still image, a video, or an audio
/// recording. Only changes the nouns ("this image", "this video", "this
/// recording"); the rules are the same.
public enum NarrativeSubject: String, Sendable, Codable {
    case image
    case video
    case audio

    /// "image", "video", or "recording".
    var noun: String {
        switch self {
        case .image: return "image"
        case .video: return "video"
        case .audio: return "recording"
        }
    }

    /// What a check can wrongly flag: "untouched photos", "untouched
    /// videos", or "untouched recordings".
    var untouched: String {
        switch self {
        case .image: return "untouched photos"
        case .video: return "untouched videos"
        case .audio: return "untouched recordings"
        }
    }
}
