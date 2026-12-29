import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `OtherDoorTurns.swift` | Watch and settle other-session activity, one step per call the agent made: a call traced inside another (an `app` call's action, a batch's steps, a pane's first reads) folds into the call that ran it, which carries the worst outcome of what it ran and, as a batch, is named by the steps that ran |

@MainActor
public final class OtherDoorTurns {
    public static let shared = OtherDoorTurns()
    private var open: [String: MacChatTurnLifecycleState] = [:]
    private var placed: [String: String] = [:]
    private var folds: [String: Folds] = [:]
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
        folds.removeAll()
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
            folds.removeAll()
            if self.generation == generation { self.generation = nil }
        }
        let kinds = Self.outputKinds.union(TurnTraceEvent.terminalKinds).union([
            TurnLifecycleMilestone.turnAccepted.rawValue, "tool.dispatch", "provider.roundOutput", "stream.tick",
            "account.waiting", "provider.waiting", "provider.reconnecting", "provider.credits"
        ])
        let subscription = await TurnTraceBus.shared.subscribe(capacity: 256, kinds: kinds)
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
            if !ended { show(sessionId, appModel) }
        }
        await settle { await TurnTraceBus.shared.unsubscribe(subscription.id) }
    }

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
        if let earlier = open[sessionId]?.identity.turnId { folds[earlier] = nil }
        open[sessionId] = MacChatTurnLifecycleState(identity: identity, startedAt: startedAt)
        turns.invalidateLifecycleRepairReads(for: sessionId)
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
        case "account.waiting", "provider.waiting", "provider.reconnecting", "provider.credits":
            guard case .object(let payload) = event.payload, case .string(let detail)? = payload["detail"] else { return nil }
            kind = .activity(MacChatTurnActivityBoundary.notice(kind: event.kind, text: detail, identity: identity, at: event.ts))
        case "tool.dispatch":
            if case .object(let payload) = event.payload, case .string(let name)? = payload["shown"] ?? payload["name"],
               case .string(let phase)? = payload["phase"], phase == "begin" || phase == "end" {
                let callID = payload["callID"]?.stringValue
                let ending = phase == "end" ? MacChatTurnActivityBoundary.Within(name: name, receipt: payload["receipt"]) : nil
                let fold = folded(event.turnId, call: callID, inside: payload["parentId"]?.stringValue, ends: phase == "end", within: ending)
                if case .step(let within) = fold {
                    let step = payload["step"]?.stringValue
                    kind = .activity(phase == "begin"
                        ? MacChatTurnActivityBoundary.toolUse(name: name, args: [:], callID: callID, identity: identity, at: event.ts, step: step)
                        : MacChatTurnActivityBoundary.toolResult(name: name, tracedStatus: payload["status"]?.stringValue,
                            callID: callID, identity: identity, at: event.ts,
                            steps: MacChatTurnActivityBoundary.ran(payload["receipt"]?.objectValue?["resultReceipt"]), within: within,
                            step: step))
                } else {
                    kind = .moved(nil)
                }
            } else {
                kind = .working(action: nil)
            }
        case let output where Self.outputKinds.contains(output):
            kind = .streamProgress(accumulatedUTF16Length: state.presentation.streamedTextLength + 1)
        case "stream.tick":
            let tick = event.payload.objectValue
            if tick?["thinking"] == .bool(true) {
                kind = .thinking
            } else if tick?["words"] == .bool(true) {
                kind = .streamProgress(accumulatedUTF16Length: state.presentation.streamedTextLength + 1)
            } else if case .string(let call)? = tick?["call"], case .int(let bytes)? = tick?["bytes"] {
                kind = .moved(TurnCallWriting(call: call, bytes: Int(bytes)))
            } else {
                kind = .moved(nil)
            }
        case let terminal where TurnTraceEvent.isTerminalKind(terminal):
            open[sessionId] = nil
            folds[event.turnId] = nil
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

    private enum Fold {
        case inner
        case step(MacChatTurnActivityBoundary.Within?)
    }

    private struct Folds {
        var step: [String: String] = [:]
        var worst: [String: MacChatTurnActivityBoundary.Within] = [:]
    }

    private func folded(_ turn: String, call: String?, inside parent: String?, ends: Bool,
                        within: MacChatTurnActivityBoundary.Within?) -> Fold {
        var fold = folds[turn] ?? Folds()
        defer { folds[turn] = fold.step.isEmpty && fold.worst.isEmpty ? nil : fold }
        if let parent, let step = fold.step[parent] {
            if let call { fold.step[call] = ends ? nil : step }
            if let within { fold.worst[step] = within.worse(than: fold.worst[step]) }
            return .inner
        }
        guard let call else { return .step(nil) }
        if ends {
            fold.step[call] = nil
            return .step(fold.worst.removeValue(forKey: call))
        }
        fold.step[call] = call
        return .step(nil)
    }
}
