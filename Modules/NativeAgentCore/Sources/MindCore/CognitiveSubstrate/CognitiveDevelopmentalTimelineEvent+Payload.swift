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
            externalEvidenceIds: object["externalEvidenceIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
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
        ]
        if let artifactId {
            obj["artifactId"] = .string(artifactId.uuidString)
        }
        return .object(obj)
    }
}
