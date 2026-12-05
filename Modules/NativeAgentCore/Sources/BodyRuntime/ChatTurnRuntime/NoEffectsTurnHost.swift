import SenseCore
import PersistenceCore
// Blueprint: | `NoEffectsTurnHost.swift` | Effect-free host profile shared by turn program calls |

protocol NoEffectsTurnHost: OwnedProgramHostProfile {}

extension NoEffectsTurnHost {
    var actionIDs: [String] { [] }
    var floorReasons: Set<String> { [] }
    var scriptKey: String { "" }
    func action(_ id: String) -> OwnedProgramAction? { nil }
    func canonicalAction(_ id: String) -> String { id }
    func callArgumentsForEvidence(_ id: String, given: [JSONValue]) throws -> [JSONValue] {
        _ = try doorInput(id: id, given: given).get()
        return given
    }
    func opensHomeItem(_ input: [String: JSONValue]) -> Bool { false }
    func secretLine(_ text: String) -> Bool { false }
    func evidence(_ receipt: JSONValue) -> OwnedProgramReceiptEvidence {
        .init(successful: false, waiting: false, resultClass: "refused", pending: false, effectUnconfirmed: false)
    }
    func receiptField(_ key: String, in receipt: JSONValue) -> JSONValue? { nil }
    func perform(_ input: [String: JSONValue], execution: OwnedProgramExecution) async -> JSONValue { .null }
}
