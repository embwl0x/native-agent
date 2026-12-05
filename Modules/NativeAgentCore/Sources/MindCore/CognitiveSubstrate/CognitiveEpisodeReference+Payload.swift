import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveEpisodeReference+Payload.swift` | Checked episodic reference payload codec |

extension CognitiveEpisodeReference {
    init?(payload: JSONValue) {
        guard let object = payload.objectValue,
              let id = object["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let title = object["title"]?.stringValue,
              let summary = object["summary"]?.stringValue,
              let occurredAt = object["occurredAt"]?.numberValue(coercingStrings: false, finiteOnly: false).map(Date.init(timeIntervalSince1970:)) else {
            return nil
        }
        self.init(
            id: id,
            title: title,
            summary: summary,
            occurredAt: occurredAt,
            evidenceNodeIds: object["evidenceNodeIds"]?.arrayValue?.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) } ?? [],
            externalEvidenceIds: object["externalEvidenceIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
            lineageId: object["lineageId"]?.stringValue ?? ""
        )
    }

    func toJSON() -> JSONValue {
        .object([
            "id": .string(id.uuidString),
            "title": .string(title),
            "summary": .string(summary),
            "occurredAt": .double(occurredAt.timeIntervalSince1970),
            "evidenceNodeIds": .array(evidenceNodeIds.map { .string($0.uuidString) }),
            "externalEvidenceIds": .array(externalEvidenceIds.map { .string($0) }),
            "lineageId": .string(lineageId),
        ])
    }
}
