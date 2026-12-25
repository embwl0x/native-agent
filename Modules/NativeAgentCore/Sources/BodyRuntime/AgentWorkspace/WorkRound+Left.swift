import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkRound+Left.swift` | What a round of an own thing got further by, read from its acts and never from what was said: a hand that went through for the first time, something it wrote down that names what it read outside the agent's own records, or something made |

extension WorkRound {
    static func left(_ item: DeskItem?, turn: String, session: String, acts: [MemoryManagerAct], outputs: [String], dataRoot: URL) async throws -> DeskLeft? {
        guard item?.isPursuit == true else { return nil }
        var left: DeskLeft
        if let hand = try await learned(acts, dataRoot: dataRoot) { left = hand }
        else if let words = MemoryManagerAct.found(in: acts, ownRecords: dataRoot) { left = DeskLeft(.found, words: words) }
        else if !outputs.isEmpty { left = DeskLeft(.made, words: "") }
        else { return nil }
        let heard = try await ExperienceStore.at(dataRoot).experience(turn)
        if heard?.attribution?.speaker == .myself, let answer = heard?.owes["answer"]?.evidence, answer.source == TurnRunner.transcriptRef(session, "").source {
            left.answer = session + "/" + answer.id
        }
        return left
    }

    private static func learned(_ acts: [MemoryManagerAct], dataRoot: URL) async throws -> DeskLeft? {
        let store = ExperienceStore.at(dataRoot)
        for id in MemoryManagerAct.ids(in: acts) {
            guard let act = try await store.experience(id), act.outcome?.status == "ok", let verb = act.outcome?.domain,
                  let mark = act.evidence.first(where: { $0.source == ExperienceStore.handSource })?.id else { continue }
            let hand = String(mark.prefix { $0 != "@" }) + "@"
            let before = try await store.tried(through: Date(), sinceFailuresAreNamed: false) { $0 == verb }
                .contains { !$0.failed && $0.at < act.at && $0.hand?.hasPrefix(hand) == true }
            guard !before, let standing = try Hand.at(verb, root: dataRoot), standing.mark.hasPrefix(hand) else { continue }
            return DeskLeft(.can, words: standing.does.trimmedNonEmpty ?? standing.name, thing: "page:tools/" + standing.id)
        }
        return nil
    }
}
