import Foundation
import NativeAgentCore
import NativeAgentShared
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
        let head = text.prefix(cap)
        guard head.endIndex < text.endIndex else { return text }
        guard let boundary = SentenceEnd.boundary(in: head) else { return "" }
        return String(text[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func wholeSentences(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let told = sentenceEndClip(text, cap: limit - 2)
        return told.isEmpty ? "…" : told + " …"
    }

    public static func wordClip(_ text: String, cap: Int) -> String {
        guard cap > 0 else { return "" }
        let head = text.prefix(cap)
        return head.endIndex == text.endIndex ? text : TextBoundary.words(head).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
