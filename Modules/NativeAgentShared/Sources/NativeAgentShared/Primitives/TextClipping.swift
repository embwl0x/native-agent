// Blueprint: | `TextClipping.swift` | Character prefixes with required nonnegative limits or negative limits meaning unlimited |

public enum TextClipping {
    public static func prefix(_ text: String, to limit: Int) -> String {
        let head = text.prefix(limit)
        return head.endIndex == text.endIndex ? text : String(head)
    }

    public static func prefixOrWhole(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters >= 0 else { return text }
        return prefix(text, to: maxCharacters)
    }
}
