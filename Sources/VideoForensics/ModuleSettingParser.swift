import Foundation

/// Reads the raw `key: value` strings of the config sections this module
/// owns (`video:` and `audio:`), with messages naming `section.key`.
enum ModuleSettingParser {
    static func bool(_ section: String, _ key: String, _ value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "yes": return true
        case "false", "no": return false
        default: throw VideoForensicsError.invalidConfig("\(section).\(key) must be true or false, got \"\(value)\"")
        }
    }

    static func int(_ section: String, _ key: String, _ value: String) throws -> Int {
        guard let parsed = Int(value) else {
            throw VideoForensicsError.invalidConfig("\(section).\(key) must be a whole number, got \"\(value)\"")
        }
        return parsed
    }

    static func double(_ section: String, _ key: String, _ value: String) throws -> Double {
        guard let parsed = Double(value), parsed.isFinite else {
            throw VideoForensicsError.invalidConfig("\(section).\(key) must be a number, got \"\(value)\"")
        }
        return parsed
    }

    /// An inline `[a, b, c]` list, or a single bare entry.
    static func list(_ section: String, _ key: String, _ value: String) throws -> [String] {
        var inner = value
        if inner.hasPrefix("[") {
            guard inner.hasSuffix("]") else {
                throw VideoForensicsError.invalidConfig("\(section).\(key) must be a list like [a, b], got \"\(value)\"")
            }
            inner = String(inner.dropFirst().dropLast())
        }
        return inner.split(separator: ",").map { unquoted(String($0).trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
