import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Whose.swift` | Whose words an earlier call read, from its receipt; a row saved before that was kept says what its action declares, and a script or ability that never knew says not recorded |

extension ChatTranscriptEvidenceRendering {
    package static func recordedWords(_ metadata: [String: JSONValue]) -> [String] {
        if let saved = metadata["receiptEvidence"]?.objectValue?[WhoseWords.key] {
            return saved.arrayValue?.compactMap(\.stringValue) ?? saved.stringValue.map { [$0] } ?? []
        }
        guard let name = metadata["toolName"]?.stringValue, !name.isEmpty else { return [] }
        let given = metadata["inputJSON"], input = given?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) } ?? given
        let ran = ToolNameAliases.ranCall(name, input: input?.objectValue ?? [:])
        let action = ran.tool == "app" ? ran.input["action"]?.stringValue : nil
        if input?.objectValue != nil, ran.tool == "app", action == nil, ran.input["script"] == nil, ran.input["actions"] == nil { return [] }
        let declared = ran.tool == "app" ? action.flatMap(AppActionBinding.declaredBinding)?.whose : AppActionBinding.declaredSchema(ran.tool)?.whose
        guard let declared else { return [WhoseWords.notRecorded] }
        return declared.label(input: ran.tool == "app" ? ran.input["args"]?.objectValue ?? [:] : ran.input, answer: .null).map { [$0] } ?? []
    }
}
