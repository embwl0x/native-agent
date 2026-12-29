// Blueprint: | `TextClipping.swift` | Character prefixes and inclusive limits for ellipsized text |

public enum TextClipping {
    public static func ellipsized(_ text: String, _ limit: Int) -> String {
        guard limit > 0 else { return "" }
        let head = text.prefix(limit)
        return head.endIndex == text.endIndex ? text : String(head.dropLast()) + "…"
    }

    public static func prefix(_ text: String, to limit: Int) -> String {
        let head = text.prefix(limit)
        return head.endIndex == text.endIndex ? text : String(head)
    }

    public static func prefixOrWhole(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters >= 0 else { return text }
        return prefix(text, to: maxCharacters)
    }
}
