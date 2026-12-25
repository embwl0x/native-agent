import Foundation
import MindCore
import NativeAgentCore
import SenseCore
// Blueprint: | `EngineSleep+Lessons.swift` | The lessons and hands that showed in this night's window that they do not help, each told once with its count and what is left to do: a lesson one rewrite, then a hand, or the app's fault on the Desk; a hand mended or lifted. Lessons the agent saved itself about one act are offered to it as one call the night another is saved. The agent does it, never the night |

extension EngineSleep {
    static func unhelpful(dataRoot: URL, since: Date, through: Date) async throws -> [KnowHow.Proof] {
        let now = try await proofs(dataRoot, through).filter { $0.value.helped == false }
        guard !now.isEmpty else { return [] }
        let before = try await proofs(dataRoot, since)
        return now.filter { before[$0.key]?.helped != false || before[$0.key]?.earlier != $0.value.earlier }.map(\.value)
            .sorted { ($0.beside.failed, $0.lesson) > ($1.beside.failed, $1.lesson) }
    }

    private static func proofs(_ dataRoot: URL, _ at: Date) async throws -> [String: KnowHow.Proof] {
        let hands = try await KnowHow.hands(dataRoot: dataRoot, through: at).map { ($0.hand.mark, $0.proof) }
        return try await KnowHow.proofs(dataRoot: dataRoot, through: at).merging(hands) { lesson, _ in lesson }
    }

    static func alike(dataRoot: URL, since: Date, through: Date) async throws -> [String] {
        try await KnowHow.savedAlike(dataRoot: dataRoot, since: since, through: through).map { act, ids in
            "You saved \(ids.count) lessons about \(AgentScreen.clip(act, 40)). If they say one thing, make them one: "
                + "memory.commit {text, kind:\"skill\", supersedes:[" + ids.prefix(3).map { "\"\($0)\"" }.joined(separator: ",") + "]}."
        }
    }

    static func line(_ proof: KnowHow.Proof) -> String {
        let act = AgentScreen.clip(proof.failure.act, 40), code = AgentScreen.clip(proof.failure.code, 40)
        if let hand = proof.hand {
            return "A hand does not help: \(act) [\(code)] failed \(proof.beside.failed) of \(proof.beside.count) in my hand \(AgentScreen.clip(hand, 40)), "
                + "\(proof.without.failed) of \(proof.without.count) without it. Mend it (ability.save) or lift it: ability.disable {id:\"\(proof.lesson)\"}."
        }
        let left = proof.earlier == 0 ? "Say it once more, differently: memory.rewrite {id:\"\(proof.lesson)\", text}."
            : "Reworded already: make it a hand, ability.save {id, description, code, answers:{\"\(proof.failure.act)\":{}}, "
                + "learned:{lessons:[\"\(proof.lesson)\"], failure:\"\(proof.failure.code)\"}}, or desk.add it as the app's fault with this count."
        return "A lesson does not help: \(act) [\(code)] failed \(proof.beside.failed) of \(proof.beside.count) with it, "
            + "\(proof.without.failed) of \(proof.without.count) without it. " + left
    }
}
