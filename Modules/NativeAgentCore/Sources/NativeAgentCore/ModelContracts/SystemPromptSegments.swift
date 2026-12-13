import Foundation
// Blueprint: | `SystemPromptSegments.swift` | Stable and volatile system prompt segments |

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

    public var textBlockLayout: (texts: [String], lastStableIndex: Int) {
        var texts = [stable].filter { !$0.isEmpty }
        let lastStableIndex = texts.count - 1
        if !dynamic.isEmpty { texts.append(dynamic) }
        for index in texts.indices.dropLast() { texts[index] += Self.separator }
        return (texts, lastStableIndex)
    }

    public func reassembles(into system: String) -> Bool {
        combined.utf8.elementsEqual(system.utf8)
    }
}
