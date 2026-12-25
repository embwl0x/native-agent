import Foundation
import NativeAgentShared
import DeskCore
import MindCore
import PersistenceCore
// Blueprint: | `PersonalityFace+LatelyInMind.swift` | Personality's `lately` facts: what lately arrived in the agent's self or left it, by whom and why |

extension NativeAgentEngine {
    func personalityLately() async -> JSONValue {
        do {
            let storage = try await MemoryStore.selfStorage(dataRoot: persona.dataRoot)
            let passings = try await storage.selfPassings(limit: 48).compactMap(Self.latelyRow).prefix(12)
            return .object(["state": .string("available"), "passings": .array(Array(passings))])
        } catch {
            return .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
    }

    private static func latelyRow(_ passing: SelfInMind.Passing) -> JSONValue? {
        let part = passing.part
        guard let line = part.text.split(whereSeparator: \.isNewline)
            .map({ line in line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        let surface = part.document.hasPrefix(SelfInMind.surfacePrefix) ? String(part.document.dropFirst(SelfInMind.surfacePrefix.count)) : nil
        let document: String = PersonaEngine.personalityDocSpecsFixed.first { $0.id == part.document }?.title
            ?? surface.map { "surface guidance for " + $0 } ?? part.document.capitalized
        var words: [String]
        if passing.leftAt != nil {
            let by = passing.leftBy ?? part.author.rawValue
            words = ["Left " + document, SelfInMind.Author(rawValue: by).map(latelyWho) ?? "by " + by]
            if let reason = passing.leftReason.flatMap(latelyWhy) { words.append(reason) }
        } else {
            words = ["Arrived in " + document, latelyWho(part.author)]
            let memories = (part.origin ?? "").split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("memory:") }.count
            if memories > 0 { words.append("from \(memories) " + (memories == 1 ? "memory" : "memories")) }
        }
        return .object(["id": .string("lately:" + part.id), "title": .string(MemoryTextClip.sentenceClip(line, cap: 100)),
            "detail": .string(words.joined(separator: " · ")), "at": .string(passing.at)])
    }

    private static func latelyWho(_ author: SelfInMind.Author) -> String {
        switch author {
        case .agent: "by me"
        case .user: "by you"
        case .lesson: "from an approved lesson"
        case .account: "from a document on disk"
        case .memory: "from my memory of you"
        }
    }

    private static func latelyWhy(_ reason: String) -> String? {
        let rested = "rested as memory "
        if reason.hasPrefix(rested) {
            let because = reason.range(of: ": ").map { String(reason[$0.upperBound...]) } ?? ""
            return "rested into memory" + (because.isEmpty ? "" : ": " + because)
        }
        switch reason {
        case "persona_tool_write": return "rewritten"
        case "persona_section_appended": return "a section was added"
        case "persona_document_saved": return "edited in the Personality editor"
        case "rem_lesson_approved": return "an approved lesson was added"
        case "edited on disk", "user_regenerated": return nil
        case "reset": return "reset"
        default: return reason.isEmpty ? nil : reason
        }
    }
}
