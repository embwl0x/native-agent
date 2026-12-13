import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CognitiveSchemaProposal+Payload.swift` | Checked cognitive schema proposal payload codec |

extension CognitiveSchemaProposal {
    static let artifactKind = "schema_proposal"

    var artifactWrite: CognitiveArtifactWrite {
        CognitiveArtifactWrite(kind: Self.artifactKind, id: id, status: "referenced", score: confidence, payload: toJSON())
    }

    init?(payload: JSONValue) {
        guard let object = payload.objectValue,
              let id = object["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let title = object["title"]?.stringValue,
              let body = object["body"]?.stringValue,
              let target = object["target"]?.stringValue,
              let createdAt = object["createdAt"]?.numberValue(coercingStrings: false, finiteOnly: false).map(Date.init(timeIntervalSince1970:)) else {
            return nil
        }
        self.init(
            id: id,
            title: title,
            body: body,
            target: target,
            confidence: object["confidence"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            createdAt: createdAt,
            evidenceNodeIds: object["evidenceNodeIds"]?.arrayValue?.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) } ?? [],
            externalEvidenceIds: object["externalEvidenceIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
            lineageId: object["lineageId"]?.stringValue ?? ""
        )
    }

    func toJSON() -> JSONValue {
        .object([
            "id": .string(id.uuidString),
            "title": .string(title),
            "body": .string(body),
            "target": .string(target),
            "confidence": .double(confidence),
            "createdAt": .double(createdAt.timeIntervalSince1970),
            "evidenceNodeIds": .array(evidenceNodeIds.map { .string($0.uuidString) }),
            "externalEvidenceIds": .array(externalEvidenceIds.map { .string($0) }),
            "lineageId": .string(lineageId),
        ])
    }
}
