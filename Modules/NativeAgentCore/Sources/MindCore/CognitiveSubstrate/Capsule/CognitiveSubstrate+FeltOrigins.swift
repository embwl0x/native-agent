import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+FeltOrigins.swift` | `CognitiveSubstrate.feltDayOrigins`: shared felt-day provenance |

public struct CognitiveFeltOrigin: Sendable, Equatable {
    private var subject: CognitiveSubjectReference
    public var metadata: [String: String]

    public var subjectType: String {
        get { subject.type }
        set { subject.type = newValue }
    }

    public var subjectID: String {
        get { subject.id }
        set { subject.id = newValue }
    }

    init(node: CognitiveNode) {
        subject = CognitiveSubjectReference(type: node.subjectReference.type, id: node.subjectReference.id)
        metadata = node.metadata.compactMapValues { value in
            if case .string(let text) = value { return text }
            return nil
        }
    }

    public var studioEntryID: String? { subject.studioEntryID }
}

public extension CognitiveSubstrate {
    func feltDayOrigins(at now: Date) async -> [CognitiveFeltOrigin] {
        guard configuration.enabled else { return [] }
        let ranked = feltDayNodes(at: now).sorted(by: Self.feltDayStronger)
        return ranked.map(CognitiveFeltOrigin.init(node:))
    }
}
