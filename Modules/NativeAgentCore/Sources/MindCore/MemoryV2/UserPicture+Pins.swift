import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `UserPicture+Pins.swift` | Standing fact eligibility and source attribution |

extension UserPicture {
    static func userFacts(dataRoot: URL, memories: [StoredMemory], now: Date = Date()) -> [Fact] {
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, memories.map(\.metadata))
        return memories.compactMap { m -> Fact? in
            guard let content = Self.userFactText(m, now: now) else { return nil }
            let text = MemoryDataProvenance.presentation(
                MemorySenseProvenance.presentation(content, metadata: m.metadata), metadata: m.metadata, trust: trust)
            return Fact(id: MemoryStorage.contextRecordID(m.id), text: text)
        }
    }

    private static func userFactText(_ memory: StoredMemory, now: Date) -> String? {
        guard let kind = MemoryRecallScoring.kind(of: memory.metadata), userIdentityKinds.contains(kind),
              MemoryLifecycle.isRecallEligible(memory.lifecycle),
              MemoryRecallScoring.hasStarted(validFrom: memory.validFrom, at: now),
              MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: memory.validTo, at: now),
              !MemoryStorage.metadataFlag(memory.metadata, MemoryStorage.pendingAdmissionKey),
              MemoryCandidateQuality.isDurableCandidate(text: memory.content) else { return nil }
        let content = MemoryTextClip.memoryDisplayText(memory.content.replacingOccurrences(of: "\n", with: " "), kind: kind)
        return content.isEmpty ? nil : content
    }

    static let userIdentityKinds: Set<String> = MemoryKindStamp.personKinds

    public static func pinFailure(kind: String?) -> ToolFailureError? {
        if userIdentityKinds.contains(kind ?? "") { return nil }
        return ToolFailureError("Pins carry facts about the user; \(kind ?? "a memory with no kind") is excluded.", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
            code: "memory_pin_kind_excluded", status: .refused,
            instruction: "Leave it unpinned; read saved memories with memory.list.", recovery: .inspect)
    }
}
