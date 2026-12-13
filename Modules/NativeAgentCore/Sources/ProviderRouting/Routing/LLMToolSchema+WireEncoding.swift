import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LLMToolSchema+WireEncoding.swift` | Checked provider tool schema parameters |

public extension LLMToolSchema {
    func checkedParameters() throws -> JSONValue {
        let value = try JSONDecoder().decode(JSONValue.self, from: parametersJSON)
        guard case .object = value else {
            throw LLMError.providerError(message: "Tool schema \(name) must be a JSON object. Repair its catalog declaration before using it.")
        }
        return value
    }
}
