import Foundation
import NativeAgentCore
// Blueprint: | `MemoryTextClip.swift` | `MemoryTextClip`: shared sentence/word-safe display clipping and bounded memory text presentation |


public let memoryRecallContentCap = 2000

public let memoryRecallPreviewCap = 200



public enum MemoryTextClip {

    public static func memoryDisplayText(_ text: String, kind: String? = nil) -> String {
        MemoryDisplayText.display(text, kind: kind)
    }

    public static func sentenceClip(_ text: String, cap: Int) -> String {
        let clipped = sentenceEndClip(text, cap: cap)
        return clipped.isEmpty ? wordClip(text, cap: cap) : clipped
    }

    public static func sentenceEndClip(_ text: String, cap: Int) -> String {
        guard cap > 0 else { return "" }
        guard text.count > cap else { return text }
        let limit = text.index(text.startIndex, offsetBy: cap)
        guard let boundary = lastSentenceBoundary(in: text, upTo: limit) else { return "" }
        return String(text[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func wholeSentences(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let told = sentenceEndClip(text, cap: limit - 2)
        return told.isEmpty ? "…" : told + " …"
    }

    public static func wordClip(_ text: String, cap: Int) -> String {
        guard cap > 0 else { return "" }
        guard text.count > cap else { return text }
        let prefix = String(text.prefix(cap))
        let nextIndex = text.index(text.startIndex, offsetBy: cap)
        if text[nextIndex].isWhitespace {
            return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let lastSpace = prefix.lastIndex(where: { $0.isWhitespace }) else {
            return prefix
        }
        let clipped = String(prefix[..<lastSpace])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped.isEmpty ? prefix : clipped
    }


    private static func lastSentenceBoundary(
        in text: String, upTo limit: String.Index
    ) -> String.Index? {
        let terminators: Set<Character> = [".", "!", "?", "…"]
        let closers: Set<Character> = ["\"", "'", ")", "]", "\u{201D}", "\u{2019}", "»"]
        var boundary: String.Index? = nil
        var idx = text.startIndex
        while idx < limit {
            if terminators.contains(text[idx]) {
                var after = text.index(after: idx)
                while after < text.endIndex, closers.contains(text[after]) {
                    after = text.index(after: after)
                }
                if after <= limit,
                   after == text.endIndex || text[after].isWhitespace {
                    boundary = after
                }
            }
            idx = text.index(after: idx)
        }
        return boundary
    }
}
