import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Project.swift` | Return a pursuit's outcome to the care that opened it, once the closing turn and every contributing exchange stand as the agent's own |

extension NativeCognitionRuntime {
    func settleProjects(closedBy turn: String, in session: String) async throws {
        let epoch = await substrate.forgettingEpochs().mind
        let items = try await DeskStore(dataRoot: dataRoot).liveState().items
        for item in items where item.isPursuit && item.status.isTerminal && item.pursuit?.closedBy == turn {
            guard session == item.workSession || session == Attention.stream else { continue }
            try await settleProject(item, turn: turn, session: session, epoch: epoch)
        }
    }

    private func settleProject(_ saved: DeskItem, turn: String, session: String, epoch: UInt64) async throws {
        var item = saved
        guard let pursuit = item.pursuit, let step = item.step, step.session == Attention.stream, let began = step.turn,
              step.peers.isEmpty, step.elevated.isEmpty, !item.cares.isEmpty,
              let at = item.closedAt.flatMap(DeskClock.parseISO) else { return }
        let store = ExperienceStore.at(dataRoot)
        let stream = TurnRunner.transcriptRef(Attention.stream, "").source
        guard let thought = try await store.experience(began), thought.attribution?.speaker == .myself,
              let first = thought.evidence.first(where: { $0.source == stream }),
              let end = try await store.experience(turn), end.attribution?.speaker == .myself,
              let reply = end.owes["answer"], reply.phase == .accepted,
              let row = reply.evidence, row.source == TurnRunner.transcriptRef(session, "").source else { return }
        let opening = Attention.stream + "/" + first.id, answer = session + "/" + row.id
        var sources: Set<String> = [opening, answer]
        if session == Attention.stream, !item.endedInOwnRound {
            guard try await ChatHistoryIndex.shared(dataRoot: dataRoot).cleanExchanges(sources) == sources else { return }
            let acts = try await WorkRound.acts(turn, session: session, dataRoot: dataRoot)
            let round = try await WorkRound.result(item, turn: turn, session: session, acts: acts, looking: false, dataRoot: dataRoot)
            let desk = DeskStore(dataRoot: dataRoot)
            _ = try await MyQueue.handled(item.handle, moments: [], by: turn, admitted: nil, round: round, store: desk)
            guard let updated = try await desk.liveState().items.first(where: { $0.handle == saved.handle }),
                  updated.pursuit?.closedBy == turn, updated.closedAt == saved.closedAt else { return }
            item = updated
        }
        if let round = item.round {
            if !round.outputs.isEmpty {
                guard let answers = round.outputAnswers, !answers.isEmpty else { return }
                for id in answers { sources.insert(item.resultExchange(id)) }
            }
            if let left = round.left {
                guard let id = left.answer else { return }
                sources.insert(item.resultExchange(id))
            }
        }
        guard try await ChatHistoryIndex.shared(dataRoot: dataRoot).cleanExchanges(sources) == sources else { return }
        let left = item.round?.left
        let learned = left?.words.trimmedNonEmpty ?? pursuit.closingWords.trimmedNonEmpty
        let results = item.roundResults
        guard learned != nil || !results.isEmpty else { return }
        let words = learned ?? "I left a result."
        let ending = item.status == .canceled ? "I let it go. " : ""
        let note = ending + words
        let places = results.map(\.words).joined(separator: ", ")
        let link = places.isEmpty || places.count > 120 ? "desk." + item.alias : places
        guard !ContextSecretContentPolicy.containsSecretLikeContent(note + " " + link + " " + pursuit.why) else { return }
        let why = TodayWords.line(pursuit.why, limit: 48)
        let detail = TodayWords.bounded(NativeContextProjectionText.clean(note), limit: CognitiveCare.noteCharacters)
        guard !detail.isEmpty, !NativeContextProjectionText.containsDisallowedControl(detail + why + link) else { return }
        await enterDoor()
        defer { leaveDoor() }
        if try await substrate.foldProject(item.handle, on: item.cares, opening: opening, answer: answer,
            note: detail, pointer: why + " · " + link, at: at, epoch: epoch) {
            await handLivedStories()
        }
    }
}
