import Foundation
import NativeAgentShared
// Blueprint: | `ConversationRecord.swift` | One form for the structured text a saved row carries, so the same row always reads the same, without a step's input and its result's words |

extension ChatMessageRecord {
    nonisolated static func canonical(_ record: ChatMessageRecord) throws -> ChatMessageRecord {
        var record = record
        record.interactionJSON = try canonicalJSON(record.interactionJSON)
        record.interactionDescriptorJSON = try canonicalJSON(record.interactionDescriptorJSON)
        record.cardFaceJSON = try canonicalJSON(record.cardFaceJSON)
        record.viewFacesJSON = try canonicalJSON(record.viewFacesJSON)
        record.metadata?.inputJSON = nil
        record.metadata?.resultSummary = nil
        return record
    }

    private nonisolated static func canonicalJSON(_ text: String?) throws -> String? {
        guard let text else { return nil }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
