import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Answer.swift` | Commit an answer, its route and the heard turn's settlement together, behind earlier writes to either identity |

extension ExperienceStore {
    public struct Answer: Codable, Sendable, Equatable {
        enum Route: Codable, Sendable, Equatable {
            case checkpoint(session: String, turn: String)
            case absent
            case bound
        }

        var birth: Experience
        let state: TurnTraceEvent.TerminalState
        var route: Route

        mutating func bind(in root: URL, requireCheckpoint: Bool) throws {
            guard case .checkpoint(let session, let turn) = route else { return }
            guard let checkpoint = try TurnCheckpoint.read(dataRoot: root, sessionId: session, turnId: turn) else {
                if requireCheckpoint { throw PersistenceCoreError.ioFailure("Answer \(birth.id) still needs its turn checkpoint.") }
                route = .absent
                return
            }
            guard Experience.answer(run: checkpoint.runId) == birth.id else {
                throw PersistenceCoreError.ioFailure("Answer \(birth.id) has another run's checkpoint.")
            }
            if let owed = checkpoint.owedDelivery(status: state.rawValue) {
                birth.addressedTo.append(owed.to)
                birth.owes[owed.key] = .init(to: owed.to)
            } else if let surface = checkpoint.replyRoute["surface"]?.stringValue, let evidence = birth.evidence.first,
                      let kind = AgentBridgeCompletionRoute.Kind(surface: surface),
                      kind == .local || kind == .callerResult && state == .completed {
                var delivery = Experience.Obligation(to: "conversation:" + session)
                delivery.phase = .accepted
                delivery.evidence = evidence
                birth.owes["deliver:conversation"] = delivery
            }
            route = .bound
        }
    }

    package static func recordAnswer(_ root: URL, _ birth: Experience, state: TurnTraceEvent.TerminalState,
                                     conversation: (session: String, turn: String)?) async {
        guard let heard = birth.cause.first else {
            log("Answer %@ has no question.", birth.id)
            return
        }
        await queued(root, [heard, birth.id]) { store in
            var answer = Answer(birth: birth, state: state,
                route: conversation.map { .checkpoint(session: $0.session, turn: $0.turn) } ?? .bound)
            do { try answer.bind(in: root, requireCheckpoint: false) }
            catch {
                await store.owe([.answer(answer)], queue: heard, cause: error.localizedDescription)
                return
            }
            await store.commit([.answer(answer)], queue: heard)
        }.value
    }

    func settleAnswer(_ pending: Answer) throws {
        var answer = pending
        if case .checkpoint = answer.route {
            _ = try database()
            try answer.bind(in: path.deletingLastPathComponent().deletingLastPathComponent(), requireCheckpoint: true)
        }
        _ = try write(moved: { $0 }) { db -> [Experience] in
            var birth = answer.birth
            guard birth.kind == .answer, let id = birth.cause.first else { throw LawError.reused(birth.id) }
            guard let heard = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first,
                  heard.kind == .heard else { throw LawError.unknown(id) }
            guard birth.id == Experience.answer(run: id) || heard.evidence.contains(where: {
                $0.source == "run" && Experience.answer(run: $0.id) == birth.id
            }) else { throw LawError.otherAttempt(id, "answer") }
            let original = try Self.original(birth.id, in: db)
            if answer.route == .absent, let original {
                guard original.addressedTo.first == birth.addressedTo.first else { throw LawError.reused(birth.id) }
                birth.addressedTo = original.addressedTo
                birth.owes = original.owes
            }
            let born = try Self.begin(birth, existing: original, in: db)
            guard let at = born?.at ?? original?.at else { throw LawError.unknown(birth.id) }
            let outcome = Experience.Outcome(domain: "turn", status: answer.state.rawValue)
            let changes: [Change] = switch answer.state {
            case .waiting: born == nil || heard.outcome != nil ? [] : [.progress("waiting")]
            case .completed: [.outcome(outcome),
                .obligation(key: "answer", phase: .accepted, evidence: birth.evidence.first ?? .init(source: "experience", id: birth.id))]
            case .stopped, .failed, .interrupted: [.outcome(outcome), .letGo(key: "answer", reason: answer.state == .stopped ? .cancelled : .failed)]
            }
            let still = changes.filter { Self.stillOpen($0, in: heard) }
            let ended = still.isEmpty ? nil : try Self.append(still, to: id, from: heard, in: db, at: at)
            return [born, ended].compactMap { $0 }
        }
    }
}
