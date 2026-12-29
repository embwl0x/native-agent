import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import SenseCore
// Blueprint: | `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn` settles the menus the turn left open, the windows its hand is in, observations, directory listings, held designs, looks, shown views no row took (which end) and the turn's Codex reader after deferred work or abandonment, even on Stop |

enum TurnDispatchClosure {
    nonisolated(nonsending) static func withTurn<T>(dataRoot: URL?, turn: Turn,
        afterReply: (T) -> AfterReply? = { _ in nil }, _ operation: (Turn) async throws -> T
    ) async rethrows -> T {
        var turn = turn.openingMacSight()
        let closeMenus = turn.openMacMenus()
        let leaveWindows = turn.openMacWindows(as: turn[WorkConversation.Wake.self].map { "My work on \($0.item.alias)" }
            ?? (turn.askedByUser ? "My chat with the user" : "Another conversation of mine"), answersUser: turn.askedByUser)
        turn.openMacRoom()
        let observations = turn[ScriptObservations.self]?.turnID == turn.id ? nil : ScriptObservations(turn.id)
        if let observations { turn[ScriptObservations.self] = observations }
        let listings = turn[FileSystemActions.Listings.self]?.turnID == turn.id ? nil
            : FileSystemActions.Listings(turn.id, reader: { ScriptObservations.Scope($0, surface: $1) })
        if let listings { turn[FileSystemActions.Listings.self] = listings }
        let operations = turn[DoorOperations.self]?.turnID == turn.id ? nil : DoorOperations(turn.id)
        if let operations { turn[DoorOperations.self] = operations }
        if turn[SessionStory.Looks.self]?.turnID != turn.id { turn[SessionStory.Looks.self] = SessionStory.Looks(turn.id) }
        let reader = turn[CodexSessions.Reader.self]?.turnID == turn.id ? nil : CodexSessions.Reader(turn.id)
        if let reader { turn[CodexSessions.Reader.self] = reader }
        let designs = turn.heldDesigns == nil ? AppToolExecutor.HeldDesigns(turn: turn.id) : nil
        if let designs { turn.heldDesigns = designs }
        let looks = turn.paneLooks == nil ? PaneLooks(turn: turn.id) : nil
        if let looks { turn.paneLooks = looks }
        let shown = turn.shownViews == nil ? ShownViews(turn: turn.id) : nil
        if let shown { turn.shownViews = shown }
        let bus = TurnTraceContext.bus
        let close: @Sendable () async -> Void = { [turn] in
            await NativeAgentCore.settle {
                closeMenus?()
                leaveWindows?()
                observations?.close()
                listings?.close()
                operations?.close()
                designs?.clear()
                looks?.clear()
                for view in shown?.take() ?? [] { await view.end() }
                await reader?.close()
                TurnTraceContext.$bus.withValue(bus) {
                    TurnTraceContext.$turnId.withValue(turn.id) {
                        if dataRoot != nil { TurnTraceBus.fireFromContext(kind: "tool.dispatch.closed", turn: turn) }
                    }
                }
            }
        }
        do {
            let result = try await operation(turn)
            if let continuation = afterReply(result) { continuation.onSettled(close) }
            else { await close() }
            return result
        } catch {
            await close()
            throw error
        }
    }
}
