import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveDevelopmentalTimelineEvent+Payload.swift` | Checked developmental timeline payload codec |

extension CognitiveDevelopmentalTimelineEvent {
    init?(payload: JSONValue) {
        guard let object = payload.objectValue,
              let id = object["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let kindRaw = object["kind"]?.stringValue,
              let kind = CognitiveDevelopmentalTimelineKind(rawValue: kindRaw),
              let title = object["title"]?.stringValue,
              let summary = object["summary"]?.stringValue,
              let occurredAt = object["occurredAt"]?.numberValue(coercingStrings: false, finiteOnly: false).map(Date.init(timeIntervalSince1970:)) else {
            return nil
        }
        let evidence = object["externalEvidenceIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        let outcome: CognitiveGrowthOutcome?
        switch object["outcome"] {
        case .string(let value)?:
            guard let parsed = CognitiveGrowthOutcome(rawValue: value) else { return nil }
            outcome = parsed
        case .null?: outcome = nil
        case nil:
            outcome = evidence.lazy.filter { $0.hasPrefix("outcome:") }
                .compactMap { CognitiveGrowthOutcome(rawValue: String($0.dropFirst("outcome:".count))) }.first
        default: return nil
        }
        self.init(
            id: id,
            kind: kind,
            title: title,
            summary: summary,
            occurredAt: occurredAt,
            artifactId: object["artifactId"]?.stringValue.flatMap(UUID.init(uuidString:)),
            lineageId: object["lineageId"]?.stringValue ?? "",
            subjectId: object["subjectId"]?.stringValue ?? "",
            instanceId: object["instanceId"]?.stringValue ?? "",
            forkMetadata: object["forkMetadata"]?.objectValue?.compactMapValues { $0.stringValue } ?? [:],
            externalEvidenceIds: evidence,
            outcome: outcome
        )
    }

    func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(id.uuidString),
            "kind": .string(kind.rawValue),
            "title": .string(title),
            "summary": .string(summary),
            "occurredAt": .double(occurredAt.timeIntervalSince1970),
            "lineageId": .string(lineageId),
            "subjectId": .string(subjectId),
            "instanceId": .string(instanceId),
            "forkMetadata": .object(forkMetadata.mapValues { .string($0) }),
            "externalEvidenceIds": .array(externalEvidenceIds.map { .string($0) }),
            "outcome": outcome.map { .string($0.rawValue) } ?? .null,
        ]
        if let artifactId {
            obj["artifactId"] = .string(artifactId.uuidString)
        }
        return .object(obj)
    }
}
