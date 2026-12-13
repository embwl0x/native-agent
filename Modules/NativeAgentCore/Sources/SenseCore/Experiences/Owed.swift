import Foundation
import NativeAgentCore
// Blueprint: | `Owed.swift` | Nonperson obligation births preserve supplied steering; existing debt settles independently |

public enum Owed {
    public enum Phase: Sendable { case owed, accepted, letGo(ObligationPhase.LetGo) }

    @discardableResult
    public static func record(_ root: URL, id: String, kind: Experience.Kind, steeredBy: [String] = ["unrecorded"], key: String, to: String,
                              phase: Phase, evidence: [Experience.Ref], born: Bool = true) -> Task<Void, Never> {
        var writes: [ExperienceStore.Write] = []
        if born, kind != .decision || to != ForPerson.person {
            var fresh = Experience(id: id, kind: kind, evidence: evidence, owes: [key: .init(to: to)], steeredBy: steeredBy)
            fresh.addressedTo = [to]
            writes.append(.begin(fresh, once: true))
        }
        switch phase {
        case .owed: break
        case .accepted: writes.append(.append([.obligation(key: key, phase: .accepted, evidence: evidence.first)], to: id, open: true))
        case .letGo(let reason): writes.append(.append([.letGo(key: key, reason: reason)], to: id, open: true))
        }
        return ExperienceStore.record(root, id, writes)
    }
}
