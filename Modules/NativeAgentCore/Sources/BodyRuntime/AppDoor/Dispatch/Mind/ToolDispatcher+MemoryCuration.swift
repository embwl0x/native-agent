import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ToolDispatcher+MemoryCuration.swift` | Execute admitted memory curation |

extension ToolDispatcher {
    func impl_forget_memory(input: ForgetMemoryArgs, surface: String) async throws -> JSONValue {
        let raw = input.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let id: String
        if case .memory(let key)? = MemoriesFaceTarget(row: raw), PresentationChoice.isMemory(key) { id = key }
        else { id = raw }
        if PresentationChoice.isMemory(id), !PresentationMemory.permits(surface) {
            return Self.memoryFailure(MemoryCuration.missingMemoryFailure())
        }
        guard !id.isEmpty else {
            return MemoryCuration.curationRefusal("forget_memory needs the memory 'id' from Memories, app memory.list or recall_memory.")
        }
        do {
            let deleted = try await memoryV2.deleteMemoryIfPresent(id: id)
            guard deleted else {
                return Self.memoryFailure(MemoryCuration.missingMemoryFailure())
            }
            return .object(["status": .string("ok"), "id": .string(id), "effects": .string("occurred")])
        } catch {
            return Self.memoryFailure(error)
        }
    }
}
