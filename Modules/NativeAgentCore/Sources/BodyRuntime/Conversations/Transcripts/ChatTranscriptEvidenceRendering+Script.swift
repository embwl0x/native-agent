import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Script.swift` | Keeps a script’s return without undo cues, naming the original length when clipped |

extension ChatTranscriptEvidenceRendering {
    static let returnedLimit = 1_600

    static func keepReturned(_ returned: JSONValue?, in evidence: inout [String: JSONValue]) {
        guard let returned, returned != .null, let encoded = try? withoutUndoCue(returned).serialize(pretty: false) else { return }
        let safe = ChatSecretRedactor.redactText(encoded)
        evidence["returned"] = safe.count > returnedLimit ? .string(safe)
            : (try? JSONValue.parse(Data(safe.utf8))) ?? .string(safe)
        clipReturned(in: &evidence, to: returnedLimit)
    }

    static func clipReturned(in fields: inout [String: JSONValue], to limit: Int) {
        guard let returned = fields["returned"], returned != .null else { return }
        let text = receiptValue(returned)
        guard text.count > limit else { return }
        if fields["returned_characters"] == nil { fields["returned_characters"] = .int(Int64(text.count)) }
        fields["returned"] = .string(String(text.prefix(limit)))
    }

    static func withoutUndoCue(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            return .object(object.filter {
                $0.key != "undo" || $0.value.objectValue?["action"] != .string("undo")
            }.mapValues(withoutUndoCue))
        case .array(let array): return .array(array.map(withoutUndoCue))
        default: return value
        }
    }

    static func sayingClipped(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        guard let total = fields["returned_characters"]?.scalarText, let text = fields["returned"]?.stringValue else { return fields }
        var fields = fields
        fields["returned_characters"] = nil
        fields["returned"] = .string(text + " [clipped: first \(text.count) of \(total) characters]")
        return fields
    }
}
