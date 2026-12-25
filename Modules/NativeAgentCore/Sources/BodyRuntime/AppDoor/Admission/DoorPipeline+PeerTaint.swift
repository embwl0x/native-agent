import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `DoorPipeline+PeerTaint.swift` | Say whose words each answer holds, from its action's declaration and what the call read; the outermost answer carries the union, and an address, link or command that stands only in someone else's words is said there |

extension DoorPipeline {
    func checkProvenance(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        _ = try PeerDataTaintDispatcher.memoryTellers(tool, input: input, surface: surface, turn: turn, rewriteChangesText: false)
        guard let words = turn.wordsRead?.call() else {
            return try await admitEffect(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        let call = CallWords(tool: tool, input: input, turn: turn)
        words.see(await call.sights())
        var result: JSONValue
        do {
            result = try await admitEffect(tool: tool, input: input, surface: surface, turn: turn.with(\.wordsRead, words), invocation: invocation)
        } catch {
            _ = words.close()
            throw error
        }
        let named = call.take(result, into: words)
        let read = words.close(naming: named)
        guard words.isOutermost, case .object(var fields) = result else { return result }
        fields[WhoseWords.key] = read.labels.isEmpty ? nil : .array(WhoseWords.shown(read.labels).map(JSONValue.string))
        fields[WhoseWords.sightKey] = read.sights.isEmpty ? nil : .string(read.sights.joined(separator: "; "))
        result = .object(fields)
        return result
    }
}
