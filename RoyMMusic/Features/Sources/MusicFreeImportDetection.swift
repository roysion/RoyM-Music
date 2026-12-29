import Foundation

/// The kind of MusicFree content found in text that another import flow was
/// asked to handle.
enum MusicFreeContentKind: Equatable {
    case subscription
    case plugin
    case none
}

/// Structural detection shared by the JSON, 洛雪 JS and MusicFree import
/// screens. It deliberately only looks at the JSON root or at MusicFree's
/// plugin entry-point markers, so malformed JSON and 洛雪 scripts keep
/// reaching their original validation paths.
enum MusicFreeContentDetector {
    static func kind(of text: String) -> MusicFreeContentKind {
        let trimmed = normalized(text)
        guard !trimmed.isEmpty else { return .none }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(
                      with: data,
                      options: [.fragmentsAllowed]
                  ) else {
                return .none
            }
            return isSubscriptionRoot(root) ? .subscription : .none
        }

        if isPluginScript(trimmed) { return .plugin }
        return .none
    }

    static func isSubscription(_ text: String) -> Bool {
        kind(of: text) == .subscription
    }

    static func isPlugin(_ text: String) -> Bool {
        kind(of: text) == .plugin
    }

    private static func normalized(_ text: String) -> String {
        var value = text
        if let first = value.unicodeScalars.first, first.value == 0xFEFF {
            value.removeFirst()
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSubscriptionRoot(_ root: Any) -> Bool {
        if let array = root as? [Any] {
            return looksLikePluginEntries(array)
        }
        guard let dictionary = root as? [String: Any] else { return false }

        if let plugins = dictionary["plugins"] as? [Any] {
            return looksLikePluginEntries(plugins)
        }
        if let nested = dictionary["data"] as? [String: Any] {
            if let plugins = nested["plugins"] as? [Any] {
                return looksLikePluginEntries(plugins)
            }
            if let entries = nested["data"] as? [Any] {
                return looksLikePluginEntries(entries)
            }
            return false
        }
        if let entries = dictionary["data"] as? [Any] {
            return looksLikePluginEntries(entries)
        }
        return false
    }

    /// A bare JSON array (or `data` array) is only treated as a MusicFree
    /// subscription when its entries look like plugin entries. Arbitrary
    /// arrays pasted into the JSON-source flow keep their normal error path.
    private static func looksLikePluginEntries(_ array: [Any]) -> Bool {
        guard !array.isEmpty else { return false }
        return array.allSatisfy { item in
            guard let dictionary = item as? [String: Any] else { return false }
            if dictionary["url"] is String { return true }
            return dictionary["name"] is String && dictionary["version"] is String
        }
    }

    private static func isPluginScript(_ text: String) -> Bool {
        // 洛雪 scripts keep their own validation path, even if they happen to
        // mention a MusicFree method name.
        guard !looksLikeLXScript(text) else { return false }

        // `getMediaSource` is the distinctive MusicFree entry point. Obfuscated
        // plugins (including the plugins in the common hebijunge subscription)
        // assign to `module[<computed key>]`, so they do not contain the literal
        // `module.exports`; accept the method pair plus a CommonJS module
        // reference instead of requiring the literal export spelling.
        guard text.contains("getMediaSource") else { return false }
        guard text.contains("search") || text.contains("getLyric") else { return false }
        return text.contains("module") || text.contains("exports")
    }

    private static func looksLikeLXScript(_ text: String) -> Bool {
        if text.contains("@name") { return true }
        return text.contains("globalThis.lx")
            || text.contains("globalThis['lx']")
            || text.contains("globalThis[\"lx\"]")
    }
}

/// Guidance shown when MusicFree content is opened in the JSON or 洛雪 import
/// screen. Keeping the messages here makes every detection path say the same
/// thing.
enum MusicFreeContentGuidance {
    static let notJSONSource = String(
        localized: "这是 MusicFree 音源（订阅或插件），不是 JSON 音源。请关闭当前页面，前往「音源」→「MusicFree 音源」导入。"
    )

    static let notLXSource = String(
        localized: "这是 MusicFree 插件，不是洛雪 JS 音源。请关闭当前页面，前往「音源」→「MusicFree 音源」导入。"
    )
}
