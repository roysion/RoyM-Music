import Foundation

/// Lightweight dot-path reader for arbitrary JSON returned by user-configured APIs.
/// Supports dictionary keys and numeric array indices, e.g. `data.items.0.artist.name`.
enum JSONTraversal {
    static func value(at path: String, in root: Any) -> Any? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return root }
        var current: Any? = root
        for rawComponent in trimmed.split(separator: ".", omittingEmptySubsequences: true) {
            var component = String(rawComponent)
            if component.hasPrefix("["), component.hasSuffix("]") {
                component = String(component.dropFirst().dropLast())
            }
            guard let candidate = current, !(candidate is NSNull) else { return nil }
            if let dictionary = candidate as? [String: Any] {
                current = dictionary[component]
            } else if let array = candidate as? [Any], let index = Int(component), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        if current is NSNull { return nil }
        return current
    }

    static func string(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        if let array = value as? [Any] {
            let parts = array.compactMap { string($0) }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        if let dictionary = value as? [String: Any] {
            return string(dictionary["name"] ?? dictionary["title"] ?? dictionary["id"])
        }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String {
            let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(cleaned)
        }
        return nil
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }
}
