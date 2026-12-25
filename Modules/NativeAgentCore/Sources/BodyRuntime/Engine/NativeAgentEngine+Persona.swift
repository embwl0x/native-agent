import Foundation
import DeskCore
import MindCore
// Blueprint: | `NativeAgentEngine+Persona.swift` | Resolve the Mac and Telegram persona command from the held documents |

extension NativeAgentEngine {
    public func personaCommand(_ argument: String) async throws -> String {
        let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: dataRoot).selfInMind())
        let name = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try PersonaSelection.choose(name, held: held)
        if !name.isEmpty { await contextFlow.personaPickerDidChange() }
        return result
    }
}
