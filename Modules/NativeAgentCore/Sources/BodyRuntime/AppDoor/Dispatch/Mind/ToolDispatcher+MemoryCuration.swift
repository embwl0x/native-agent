import Foundation
import MindCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+MemoryCuration.swift` | Execute admitted memory curation |

extension ToolDispatcher {
    func impl_forget_memory(input: ForgetMemoryArgs) async throws -> JSONValue {
        let id = input.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return MemoryCuration.curationRefusal("forget_memory needs the memory 'id' from app memory.list or recall_memory.")
        }
        do {
            let deleted = try await memoryV2.deleteMemoryIfPresent(id: id)
            guard deleted else {
                return Self.memoryFailure(MemoryCuration.missingMemoryFailure())
            }
            return .object(["status": .string("ok"), "id": .string(id)])
        } catch {
            return Self.memoryFailure(error)
        }
    }
}
