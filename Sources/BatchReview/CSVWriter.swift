import Foundation

/// Writes CSV (RFC 4180) that's safe to open in a spreadsheet.
///
/// File names, notes and error messages are untrusted, and a spreadsheet
/// runs a cell that looks like a formula: `=HYPERLINK(...)` in a file name
/// could send the rest of the sheet somewhere. Such a cell gets a leading
/// apostrophe, which makes spreadsheets treat it as text.
enum CSVWriter {
    /// What a formula can start with, including the full-width forms some
    /// spreadsheets accept as the same characters.
    private static let formulaStarts: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\u{FF1D}", "\u{FF0B}", "\u{FF0D}", "\u{FF20}"]

    static func document(_ rows: [[String]]) -> String {
        rows.map { row in row.map(cell).joined(separator: ",") + "\r\n" }.joined()
    }

    /// Every cell is quoted, needed or not. A spreadsheet whose locale
    /// separates cells with semicolons would otherwise split an unquoted
    /// `a;=1+1` and run its second half.
    static func cell(_ value: String) -> String {
        "\"" + defused(value).replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func defused(_ value: String) -> String {
        // Leading white space doesn't stop a formula, and a leading tab or
        // line break is itself a known way to start one.
        guard let first = value.unicodeScalars.first else { return value }
        let significant = value.unicodeScalars.first { !$0.properties.isWhitespace && $0.properties.generalCategory != .format }
        let isFormula = significant.map(formulaStarts.contains) ?? false
        let startsWithControl = first == "\t" || first == "\r" || first == "\n"
        return isFormula || startsWithControl ? "'" + value : value
    }
}
