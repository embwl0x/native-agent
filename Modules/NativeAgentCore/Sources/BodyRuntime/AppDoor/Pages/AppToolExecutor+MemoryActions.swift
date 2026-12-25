import PersistenceCore
import Foundation
import MindCore
import NativeAgentCore
// Blueprint: | `AppToolExecutor+MemoryActions.swift` | Memory owner and checked rewrite actions |

extension AppToolExecutor {
    @concurrent static func memoryOwner(dataRoot: URL) async -> MemoryStore {
        MemoryStore.resolvedOwner(dataRoot: dataRoot)
    }

    @concurrent static func curateMemory(tool: String, root: URL, input: [String: JSONValue], surface: String,
                                               turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let curation = MemoryCuration(memoryV2: MemoryStore.resolvedOwner(dataRoot: root), dataRoot: root)
        return tool == "list_memories"
            ? try await curation.listMemories(input: input, surface: surface, persona: nil, reach: turn.reach)
            : try await curation.rewriteMemory(turn: turn, invocation: invocation, input: input, surface: surface, persona: nil)
    }

    @concurrent static func checkMemoryRewrite(root: URL, input: [String: JSONValue], surface: String, turn: Turn) async throws {
        _ = try await MemoryCuration(memoryV2: MemoryStore.resolvedOwner(dataRoot: root), dataRoot: root)
            .rewriteTarget(input: input, surface: surface, persona: nil, turn: turn)
    }
}
