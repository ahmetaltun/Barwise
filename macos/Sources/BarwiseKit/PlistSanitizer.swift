import Foundation

/// A plist value with all identifying details removed.
public enum SanitizedValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case date(String)
    case dataSummary(byteCount: Int)
    indirect case nestedPlist(SanitizedValue)
    case array([SanitizedValue])
    case dictionary([String: SanitizedValue])
}

/// Sanitized representation of one menu bar plist.
public struct SanitizedPlistReport: Codable, Equatable, Sendable {
    public var target: MenuBarPlistTarget
    public var root: SanitizedValue

    public init(target: MenuBarPlistTarget, root: SanitizedValue) {
        self.target = target
        self.root = root
    }

    public func encodePrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Pure sanitizer: raw plist bytes in, anonymized report out. No file access.
public enum PlistSanitizer {
    public enum SanitizerError: Error, LocalizedError, Equatable, Sendable {
        case invalidPlist(String)

        public var errorDescription: String? {
            switch self {
            case .invalidPlist(let message):
                return "Invalid plist data: \(message)"
            }
        }
    }

    public static func sanitize(data: Data, target: MenuBarPlistTarget) throws -> SanitizedPlistReport {
        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw SanitizerError.invalidPlist(error.localizedDescription)
        }
        let anonymizer = BundleIDAnonymizer()
        let root = sanitizeValue(parsed, anonymizer: anonymizer)
        return SanitizedPlistReport(target: target, root: root)
    }

    // MARK: - Value sanitization

    static func sanitizeValue(_ value: Any, anonymizer: BundleIDAnonymizer) -> SanitizedValue {
        if let string = value as? String {
            return .string(sanitizeString(string, anonymizer: anonymizer))
        }
        if let data = value as? Data {
            if let nested = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
                return .nestedPlist(sanitizeValue(nested, anonymizer: anonymizer))
            }
            return .dataSummary(byteCount: data.count)
        }
        if let date = value as? Date {
            return .date(ISO8601DateFormatter().string(from: date))
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let typeCode = String(cString: number.objCType)
            if typeCode.hasPrefix("f") || typeCode.hasPrefix("d") {
                return .double(number.doubleValue)
            }
            return .int(Int(number.int64Value))
        }
        if let bool = value as? Bool {
            return .bool(bool)
        }
        if let array = value as? [Any] {
            return .array(array.map { sanitizeValue($0, anonymizer: anonymizer) })
        }
        if let dictionary = value as? [String: Any] {
            var result: [String: SanitizedValue] = [:]
            for key in dictionary.keys.sorted() {
                guard let child = dictionary[key] else { continue }
                let sanitizedKey = sanitizeString(key, anonymizer: anonymizer)
                result[sanitizedKey] = sanitizeValue(child, anonymizer: anonymizer)
            }
            return .dictionary(result)
        }
        return .string(sanitizeString(String(describing: value), anonymizer: anonymizer))
    }

    // MARK: - String sanitization

    /// Redacts `/Users/<name>/` segments and anonymizes third-party bundle IDs.
    ///
    /// Structural keys and values without a reverse-DNS token (for example
    /// `isAllowed`, `location`, `module:com.apple.foo`) pass through unchanged,
    /// as do `com.apple.*` and `com.barwise.*` identifiers.
    public static func sanitizeString(_ input: String, anonymizer: BundleIDAnonymizer) -> String {
        let redacted = replacingUserPath(in: input)
        return anonymizer.anonymizingBundleIDs(in: redacted)
    }

    static func replacingUserPath(in input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "/Users/[^/]+/") else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: "/Users/<redacted>/")
    }
}

/// Deterministically maps third-party bundle IDs to `com.thirdparty.app-NN`
/// aliases in first-encounter order.
public final class BundleIDAnonymizer {
    private var aliases: [String: String] = [:]
    private var nextIndex = 1

    public init() {}

    public func alias(for bundleID: String) -> String {
        if let existing = aliases[bundleID] {
            return existing
        }
        let alias = "com.thirdparty.app-\(String(format: "%02d", nextIndex))"
        nextIndex += 1
        aliases[bundleID] = alias
        return alias
    }

    public func isPreserved(_ token: String) -> Bool {
        token == "com.apple"
            || token == "com.barwise"
            || token.hasPrefix("com.apple.")
            || token.hasPrefix("com.barwise.")
    }

    /// Replaces every reverse-DNS token (at least two dots, e.g.
    /// `com.example.vendorapp`) that is not preserved. This covers standalone
    /// bundle IDs and the bundle-ID segment of `status:<bundleID>::<autosave>`
    /// strings, while leaving single-dot names such as `Vendor.app` alone.
    public func anonymizingBundleIDs(in input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9-]*(?:\\.[A-Za-z0-9-]+)+") else {
            return input
        }
        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard matches.isEmpty == false else { return input }

        var result = ""
        var cursor = 0
        for match in matches {
            let tokenRange = match.range
            let tokenText = nsInput.substring(with: tokenRange)
            let components = tokenText.split(separator: ".")
            let replacement: String
            if components.count >= 3 && isPreserved(tokenText) == false {
                replacement = alias(for: tokenText)
            } else {
                replacement = tokenText
            }
            result += nsInput.substring(with: NSRange(location: cursor, length: tokenRange.location - cursor))
            result += replacement
            cursor = tokenRange.location + tokenRange.length
        }
        result += nsInput.substring(from: cursor)
        return result
    }
}
