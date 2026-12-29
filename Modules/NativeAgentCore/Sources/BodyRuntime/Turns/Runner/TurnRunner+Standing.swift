import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnRunner+Standing.swift` | The account and model a turn thinks with: what is chosen now, the wait while none of it stands, and the turn carried on from its own checkpoint when the choice changed under it |

extension TurnRunner {
    func chosenAdmission(surface: String, model: String, reasoningEffort: String, turn: Turn) async throws -> ModelAdmission {
        let snapshot = try await engine.router.checkedRoutingSnapshot()
        var choice = turn.botContract?.choice ?? turn.providerChoice
        if choice == nil, let bound = Self.requestOnlyModel(turn.modelOverride) {
            let saved = try? snapshot.routeAdmission(for: surface, requestedModel: model, requestedReasoningEffort: reasoningEffort)
            let effort = [reasoningEffort, saved?.reasoningEffort ?? ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0 != "default" } ?? DEFAULT_REASONING_EFFORT
            choice = ProviderTurnChoice(provider: bound.providerID, model: bound.model, reasoningEffort: effort,
                fast: (turn.requestedServiceTier ?? saved?.serviceTier) == "priority")
        }
        let routed = try snapshot.routeAdmission(
            for: surface, requestedModel: model, requestedReasoningEffort: reasoningEffort, choice: choice)
        return try routed.checkedModelAdmission(serviceTierOverride: turn.requestedServiceTier)
    }

    nonisolated static func checkedAdmission(on turn: Turn) -> ModelAdmission? {
        guard turn.modelSurface != nil, turn.resumingCheckpoint == nil, turn.admission?.capabilities != nil else { return nil }
        return turn.admission
    }

    func standingAdmission(_ structured: StructuredTurnCall, turn: Turn) async throws -> ModelAdmission {
        let router = engine.router, admitted = turn.admission, route = structured.route
        if let checked = Self.checkedAdmission(on: turn) { return checked }
        let read: @Sendable () async throws -> ProviderHolds.Standing = {
            if let admitted {
                do { return .ready(try router.requireAdmittedRoute(admitted)) }
                catch {
                    guard ProviderHold(admitting: error, provider: admitted.provider, model: admitted.model) != nil else { throw error }
                }
            }
            var chosen: ModelAdmission?
            do {
                let now = try await route()
                chosen = now
                return .ready(try router.requireAdmittedRoute(now))
            } catch {
                let (provider, model) = (chosen?.provider ?? "", chosen?.model ?? "")
                guard let hold = ProviderHold(admitting: error, provider: provider, model: model) else { throw error }
                return .held(hold, model: model)
            }
        }
        if case .ready(let standing) = try await read() { return standing }
        var call = LLMCall(turn: turn, surface: structured.surface, purpose: "other")
        call.asker = .init(run: structured.runId, person: turn.originPrincipal == "person",
            since: turn.resumingCheckpoint?.acceptedAt, route: route)
        let (session, surface, run, answer, notice) = (structured.resolvedSession, structured.surface, structured.runId,
            structured.answerID, structured.noticeSink)
        call.lifetime.status = { [liveTurns] kind, text in
            liveTurns?.emit(sessionId: session, surface: surface, runId: run, answer: answer, .progress(.notice(kind: kind, text: text)))
            await notice(kind, text)
        }
        let waiting = call
        return try await TurnEngine.untilStopped(structured.cancelFlagPath) {
            try await ProviderHolds.at(router.dataRoot).standing(waiting, reading: read)
        }
    }

    func move(_ turn: inout Turn, _ resumed: inout ResumedRows, to admission: ModelAdmission, session: String,
              progress: TurnCheckpoint?) async throws {
        turn.admission = admission
        guard let root = engine.remPinsDataRoot, var record = progress else { return }
        guard record.sessionId == session, record.turnId == turn.id, record.runId == turn.run else { throw DeskContinuationError.conflict }
        record.modelAdmission = admission
        _ = TurnCheckpointWriter.persist(record, dataRoot: root)
        guard record.log?.isEmpty == false else {
            if turn.resumingCheckpoint != nil { turn.resumingCheckpoint = record }
            return
        }
        let saved = try await Self.resumedHistory(record, reader: history)
        if let boundary = try Self.historyBoundary(record, in: saved.messages) { turn.rows.replacementUserMessageID = boundary }
        turn.resumingCheckpoint = record
        resumed = saved.resumed
        resumed.moved = true
    }
}
