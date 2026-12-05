// Blueprint: | `NativeAgentEngine+ContactEntries.swift` | Bind contact writes to the engine and data root |

extension NativeAgentEngine {
    func writeContactEntry(_ entry: ContactThread.Entry) async throws {
        try await ContactThread.attempt(entry, dataRoot: dataRoot, engine: self)
    }
}
