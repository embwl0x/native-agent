import Foundation
import NativeAgentCore
// Blueprint: | `ShownRecall.swift` | What a turn was shown by recall or an exact read, each memory or lived moment with the revision of its words then; the ones a judgment was asked about; and which of them the reply stood on |

public struct RecalledMemory: Codable, Hashable, Sendable {
    package let id: ContextAtomID
    package let source: String
    package let revision: String
    package let reading: String?
    package let strength: Double?
    package var opened: Bool?
    package var followed: Bool?
    package var excerpt: String?

    package init(_ draft: ContextAtomDraft, source: String, score: ContextMemoryRecallScore?) {
        id = draft.id
        self.source = source
        revision = Self.revision(of: draft)
        reading = score?.comparison
        strength = reading == nil ? nil : score?.relevance
    }

    package var recordID: String? { source.hasPrefix("memory:") ? String(source.dropFirst("memory:".count)) : nil }

    package static func revision(of draft: ContextAtomDraft) -> String { ContextStableID.digest(parts: [draft.body]) }
}

public struct ShownRecall: Codable, Equatable, Sendable {
    package let at: Date
    package let memories: [RecalledMemory]

    package init(at: Date, memories: [RecalledMemory]) {
        self.at = at
        var seen = Set<ContextAtomID>()
        self.memories = memories.filter { seen.insert($0.id).inserted }
    }

    package func adding(_ later: Self) -> Self {
        var merged = memories
        let known = Dictionary(merged.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for item in later.memories {
            guard let index = known[item.id] else { merged.append(item); continue }
            if item.opened == true, merged[index].revision == item.revision, merged[index].opened != true {
                merged[index].followed = true
                merged[index].excerpt = item.excerpt
            }
        }
        return Self(at: at, memories: merged)
    }

}

public struct AskedRecall: Equatable, Sendable {
    package struct Line: Equatable, Sendable {
        package let memory: RecalledMemory
        package let words: String

        package var id: String { memory.recordID ?? String(memory.id.rawValue.prefix(16)) }
    }

    package let at: Date
    package let lines: [Line]

    init?(_ shown: ShownRecall, standing words: [ContextAtomID: String]) {
        at = shown.at
        lines = shown.memories.compactMap { memory in words[memory.id].map { Line(memory: memory, words: memory.excerpt ?? $0) } }
        if lines.isEmpty { return nil }
    }

    package func use(leaned ids: [String], shown: Set<String>) -> RecalledUse? {
        let lines = self.lines.filter { shown.contains($0.id) }
        guard !lines.isEmpty, Set(lines.map(\.id)).count == lines.count else { return nil }
        guard Set(ids).isSubset(of: lines.map(\.id)) else { return nil }
        return RecalledUse(at: at, leaned: lines.filter { ids.contains($0.id) }.map(\.memory),
                           unused: lines.filter { !ids.contains($0.id) }.map(\.memory))
    }
}

public struct RecalledUse: Codable, Equatable, Sendable {
    package let at: Date
    package let leaned: [RecalledMemory]
    package let unused: [RecalledMemory]
}
