import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `OtherDoorTurns.swift` | Watch and settle other-session activity |

@MainActor
public final class OtherDoorTurns {
    public static let shared = OtherDoorTurns()
    private var open: [String: MacChatTurnLifecycleState] = [:]
    private var placed: [String: String] = [:]
    private var task: Task<Void, Never>?
    private var generation: UUID?
    private static let outputKinds: Set<String> = [
        TurnLifecycleMilestone.surfaceOutputEnqueued.rawValue,
        TurnLifecycleMilestone.surfaceFirstRender.rawValue,
    ]

    public func start(_ appModel: any MacChatTurnPresentationPort) {
        guard task == nil else { return }
        let generation = UUID()
        self.generation = generation
        task = Task { await run(appModel, generation: generation) }
    }

    public func stop() -> Task<Void, Never> {
        generation = nil
        let consumer = task
        consumer?.cancel()
        open.removeAll()
        placed.removeAll()
        return Task.detached {
            await settle { await consumer?.value }
        }
    }

    private func show(_ sessionId: String, _ appModel: any MacChatTurnPresentationPort) {
        guard let state = open[sessionId] else { return }
        let turns = appModel.macChatTurns
        if let held = turns.lifecycle(for: sessionId), held.identity.turnId != state.identity.turnId,
           !held.presentation.isTerminal { return }
        turns.lifecycleBySession[sessionId] = state
    }

    private func run(_ appModel: any MacChatTurnPresentationPort, generation: UUID) async {
        defer {
            task = nil
            open.removeAll()
            if self.generation == generation { self.generation = nil }
        }
        let subscription = await TurnTraceBus.shared.subscribe(capacity: 256)
        guard self.generation == generation, !Task.isCancelled else {
            await settle { await TurnTraceBus.shared.unsubscribe(subscription.id) }
            return
        }
        for turn in ChatCancelFlag.inFlightTurns(dataRoot: appModel.macChatTurns.dataRoot) {
            admit(MacChatTurnIdentity(sessionId: turn.sessionId, turnId: turn.turnId), at: turn.acceptedAt, appModel)
        }
        for sessionId in open.keys { show(sessionId, appModel) }
        for await event in subscription.stream {
            guard self.generation == generation, !Task.isCancelled else { break }
            attend(event, appModel.macChatTurns)
            guard let sessionId = event.sessionId, let ended = reduce(event, appModel) else { continue }
            // Let the store's own publication deliver the ended turn's reply.
            if !ended { show(sessionId, appModel) }
        }
        await settle { await TurnTraceBus.shared.unsubscribe(subscription.id) }
    }

    /// Where a turn's attention is, for every door's turn and each call it makes, nested steps of a batch or a script included: a call that
    /// worked names its place on its end (`face`), and the turn's last such place becomes its attention when the model next speaks
    /// (`provider.roundOutput`). So the window moves at most once a model round, never through each read inside one, and only for the
    /// turn the conversation shows. A new turn or a turn's end clears the conversation's record.
    private func attend(_ event: TurnTraceEvent, _ turns: MacChatTurnRuntime) {
        switch event.kind {
        case "tool.dispatch":
            if case .object(let payload) = event.payload, case .string(let place)? = payload["face"] { placed[event.turnId] = place }
        case "provider.roundOutput":
            guard let place = placed.removeValue(forKey: event.turnId), let sessionId = event.sessionId,
                  turns.lifecycle(for: sessionId)?.identity.turnId == event.turnId else { return }
            turns.nowOnBySession[sessionId] = place
        case TurnLifecycleMilestone.turnAccepted.rawValue:
            placed[event.turnId] = nil
            if let sessionId = event.sessionId { turns.nowOnBySession.removeValue(forKey: sessionId) }
        case let terminal where TurnTraceEvent.isTerminalKind(terminal):
            placed[event.turnId] = nil
            if let sessionId = event.sessionId, turns.lifecycle(for: sessionId).map({ $0.identity.turnId == event.turnId }) != false {
                turns.nowOnBySession.removeValue(forKey: sessionId)
            }
        default: break
        }
    }

    @discardableResult
    private func admit(_ identity: MacChatTurnIdentity, at startedAt: Date, _ appModel: any MacChatTurnPresentationPort) -> Bool {
        let sessionId = identity.sessionId
        let turns = appModel.macChatTurns
        guard open[sessionId]?.identity != identity,
              !turns.busySessions.contains(sessionId),
              turns.activeTurnIDsBySession[sessionId] != identity.turnId,
              turns.lifecycle(for: sessionId)?.identity.turnId != identity.turnId
        else { return false }
        open[sessionId] = MacChatTurnLifecycleState(identity: identity, startedAt: startedAt)
        return true
    }

    private func reduce(_ event: TurnTraceEvent, _ appModel: any MacChatTurnPresentationPort) -> Bool? {
        guard let sessionId = event.sessionId else { return nil }
        let turns = appModel.macChatTurns
        let identity = MacChatTurnIdentity(sessionId: sessionId, turnId: event.turnId)
        if event.kind == TurnLifecycleMilestone.turnAccepted.rawValue {
            return admit(identity, at: event.ts, appModel) ? false : nil
        }
        guard let state = open[sessionId], state.identity == identity else { return nil }
        let kind: MacChatTurnLifecycleInput.Kind
        switch event.kind {
        case "provider.waiting", "provider.reconnecting":
            guard case .object(let payload) = event.payload, case .string(let detail)? = payload["detail"] else { return nil }
            kind = .activity(MacChatTurnActivityBoundary.notice(kind: event.kind, text: detail, identity: identity, at: event.ts))
        case "tool.dispatch":
            if case .object(let payload) = event.payload, case .string(let name)? = payload["shown"] ?? payload["name"],
               case .string(let phase)? = payload["phase"], phase == "begin" || phase == "end" {
                if phase == "begin" {
                    kind = .activity(MacChatTurnActivityBoundary.toolUse(name: name, args: [:], identity: identity, at: event.ts))
                } else {
                    let status = payload["status"]
                    kind = .activity(MacChatTurnActivityBoundary.toolResult(name: name,
                        result: status == .string("ok") ? .succeeded : status == .string("failed") ? .failed : .unknown,
                        identity: identity, at: event.ts))
                }
            } else {
                kind = .working(action: nil)
            }
        case let output where Self.outputKinds.contains(output):
            kind = .streamProgress(accumulatedUTF16Length: state.presentation.streamedTextLength + 1)
        case "stream.tick":
            var writing: TurnCallWriting?
            if case .object(let payload) = event.payload, case .string(let call)? = payload["call"], case .int(let bytes)? = payload["bytes"] {
                writing = TurnCallWriting(call: call, bytes: Int(bytes))
            }
            kind = .moved(writing)
        case let terminal where TurnTraceEvent.isTerminalKind(terminal):
            open[sessionId] = nil
            if turns.lifecycle(for: sessionId)?.identity == identity {
                turns.lifecycleBySession.removeValue(forKey: sessionId)
            }
            return true
        default:
            return nil
        }
        open[sessionId] = MacChatTurnLifecycleReducer.reduce(
            state, input: MacChatTurnLifecycleInput(identity: identity, kind: kind, occurredAt: event.ts)
        )
        return false
    }
}
