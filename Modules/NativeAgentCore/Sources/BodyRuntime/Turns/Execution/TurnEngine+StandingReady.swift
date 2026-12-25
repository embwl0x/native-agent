import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import SenseCore
// Blueprint: | `TurnEngine+StandingReady.swift` | While someone is writing, what every opening reads is read once: the user's core facts, Desk, the abilities and Context Flow's own ordering of what it holds, and the words written so far take their place among the memories exactly as the turn will ask for them. Nothing here is shown to anyone; a reading that fails is left for the turn, which reports it |

extension TurnEngine {
    func standReady(surface: String) async {
        guard let dataRoot = remPinsDataRoot else { return }
        let now = clock()
        async let desk = try? await DeskStore(dataRoot: dataRoot).now
        _ = try? AbilityStore(dataRoot: dataRoot).catalog()
        try? await contextFlowReady(surface: surface, dataRoot: dataRoot, now: now)
        _ = await desk
    }

    func findAhead(_ words: String, after laid: LaidHistory?, in session: String) async {
        guard let contextFlow, let dataRoot = remPinsDataRoot,
              (try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot)) == true else { return }
        let query = SessionHistoryPromptRenderer.semanticRecallQuery(
            userMessage: words, recentTurns: laid.map { Self.lastExchange($0.rows, in: session) } ?? [])
        let ticket = await contextFlow.beginQueryEmbedding(
            query, incoming: (turn: Turn(dataRoot: dataRoot, session: session), ownWords: query == words ? nil : words))
        _ = try? await ticket?.checkedValue()
    }

    private func contextFlowReady(surface: String, dataRoot: URL, now: Date) async throws {
        guard let contextFlow else { return }
        let recall = try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot)
        let associations = NativeCognitionRuntime.replySettings().associations
        var core: UserPicture?
        if recall { core = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).userPromptCore(surface: surface, preview: true) }
        await contextFlow.standReady(ContextTurnRequest(surface: ContextSurface(rawValue: surface), origin: Self.contextOrigin(for: surface),
            userMessage: "", carriedMemoryIDs: core?.ids ?? [], memoryRecallEnabled: recall,
            associationsEnabled: associations, livedRecallEnabled: recall, turnTime: now))
    }
}
