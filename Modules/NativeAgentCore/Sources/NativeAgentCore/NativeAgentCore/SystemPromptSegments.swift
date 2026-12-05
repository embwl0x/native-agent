import Foundation
// Blueprint: | `SystemPromptSegments.swift` | Stable and volatile system prompt segments |

/// System segments are a cache-layout hint: stable then dynamic must reassemble byte-for-byte into the combined prompt. Only stable content carries a cache
/// breakpoint; dynamic turn context must not.
public struct SystemPromptSegments: Sendable, Equatable {
    private static let separator = "\n\n"

    public let stable: String
    public let dynamic: String

    public init(stable: String, dynamic: String) {
        self.stable = stable
        self.dynamic = dynamic
    }

    public var combined: String {
        stable + dynamicSuffix
    }

    public var dynamicSuffix: String {
        stable.isEmpty || dynamic.isEmpty ? dynamic : Self.separator + dynamic
    }

    /// Block texts concatenate to the combined prompt; separators belong to the preceding block.
    public var textBlockLayout: (texts: [String], lastStableIndex: Int) {
        var texts = [stable].filter { !$0.isEmpty }
        let lastStableIndex = texts.count - 1
        if !dynamic.isEmpty { texts.append(dynamic) }
        for index in texts.indices.dropLast() { texts[index] += Self.separator }
        return (texts, lastStableIndex)
    }

    /// True when these segments reassemble byte-for-byte into `system`. Adapters gate the block split on this so a stale or mismatched binding can never change
    /// model-visible content.
    public func reassembles(into system: String) -> Bool {
        combined.utf8.elementsEqual(system.utf8)
    }
}
