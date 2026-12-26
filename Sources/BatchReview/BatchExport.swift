import Foundation
import ForensicLens

extension ReviewBatch {
    static let csvHeader = ["file", "type", "status", "calibrated_score", "verdict", "detectors_fired", "not_applicable",
                            "error", "review_status", "review_note", "reviewed_at"]

    /// The batch as CSV, one row per file in the order given (or as added).
    public func csv(files order: [BatchFile]? = nil) -> String {
        let dates = ISO8601DateFormatter()
        func names(_ detectors: [DetectorResult]?) -> String {
            (detectors ?? []).map(\.id).joined(separator: "; ")
        }
        let rows = (order ?? files).map { file -> [String] in
            let review = review(of: file.id)
            return [
                file.name,
                file.kind?.rawValue ?? "",
                file.status.rawValue,
                file.summary?.score.map { String(format: "%.1f", $0) } ?? "",
                file.summary?.verdict ?? "",
                names(file.summary?.fired),
                names(file.summary?.detectors.filter { $0.status == .notApplicable }),
                file.failure?.message ?? "",
                review.status.rawValue,
                review.note,
                review.updatedAt.map(dates.string(from:)) ?? "",
            ]
        }
        return CSVWriter.document([Self.csvHeader] + rows)
    }
}

/// The batch as JSON: every file with its full report, and next to it,
/// never inside it, the reviewer's decision.
public struct BatchExport: Sendable, Encodable {
    public struct File: Sendable, Encodable {
        let id: UUID
        let name: String
        let kind: BatchFileKind?
        let size: Int
        let status: String
        let summary: AnalysisSummary?
        let failure: BatchFile.Failure?
        let report: JSONValue?
        let review: Review
    }

    let batch: UUID
    let createdAt: Date
    let exportedAt: Date
    let forensicLensVersion: String
    let notice: String
    let files: [File]

    /// Said wherever scores are shown.
    public static let notice = "Scores are supporting signals, not verdicts. A high score doesn't prove manipulation, and a low one doesn't prove a file is authentic."

    /// - Parameter reports: The files' reports, by file id.
    public init(_ batch: ReviewBatch, files: [BatchFile], reports: [UUID: Data], at date: Date) throws {
        self.batch = batch.id
        createdAt = batch.createdAt
        exportedAt = date
        forensicLensVersion = ForensicLensVersion.current
        notice = Self.notice
        self.files = try files.map { file in
            File(id: file.id, name: file.name, kind: file.kind, size: file.size, status: file.status.rawValue,
                 summary: file.summary, failure: file.failure,
                 report: try reports[file.id].map { try JSONDecoder().decode(JSONValue.self, from: $0) },
                 review: batch.review(of: file.id))
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

/// Any JSON value, to put a report into the export as it is without having
/// to know which kind of report it is.
enum JSONValue: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
