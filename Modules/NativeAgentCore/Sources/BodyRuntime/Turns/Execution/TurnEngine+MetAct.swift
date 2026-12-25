import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnEngine+MetAct.swift` | Before a call that changes something runs, it meets how its files stand (`TurnEngine+FileStanding.swift`), and what the agent wrote in it meets its standing agreements, and what it wrote beside the act's name (arguments, a script's text) its lessons about that act; the files' facts hold it and the changes after it once; the nearest memory past the bar holds nothing and stands beside the answer, which `mind.met_act` records. Reads, the agent's own keeping and a call sent again as it was go straight through, and a mind with no embedding ready is not waited for |

extension TurnEngine {
    func meetAct(_ stem: TurnStem, _ calls: [ParsedToolCall]) async -> TurnProgram.MetAct? {
        guard stem.turn.doorPreview == nil else { return nil }
        let prior = stem.part.metActs
        let answered = Set(prior.flatMap(\.calls))
        let fresh = Set(calls.indices.filter {
            answered.isEmpty || TurnProgram.callDigest(name: calls[$0].name, input: calls[$0].input).map(answered.contains) != true
        })
        let changing = calls.enumerated().compactMap { at, call in Self.written(in: call, turn: stem.turn).map { (at: at, written: $0) } }
        let files = await fileFacts(before: calls, fresh: fresh, told: prior.flatMap(\.facts), stem)
        let memory = await meetMemory(changing.filter { fresh.contains($0.at) }, stem,
            excluding: prior.compactMap { $0.memory.map(ContextAtomID.init(rawValue:)) })
        stem.owed.metBeside = memory
        guard let files, let first = files.at.min() else {
            return memory.map { .init(memory: $0.id.rawValue, calls: [], words: "") }
        }
        return .init(memory: memory?.id.rawValue, facts: files.facts,
                     calls: Set(changing.map(\.at)).union(files.at).filter { $0 >= first }.sorted(),
                     words: "This has not run." + files.facts.map { " " + $0 }.joined() + "\nSent again as it is, it goes through.")
    }

    private func meetMemory(_ changing: [(at: Int, written: Written)], _ stem: TurnStem, excluding prior: [ContextAtomID]) async
        -> (id: ContextAtomID, words: String, owner: ContextPreparedTurn)? {
        guard !changing.isEmpty, let prepared = stem.wire.resolvedTurnContext.fluidContextTurn, let contextFlow,
              ambientRecallAllowed(stem.turn, sessionId: stem.sessionId, surface: stem.surface) else { return nil }
        let inFront = stem.owed.cameToMindHeld.union(stem.owed.reminders.flatMap(\.ids))
            .union(prior).union(carriedByHands(in: prepared))
        func reading(_ words: String) async -> ContextQueryEmbeddingValue? {
            guard !words.isEmpty, let ticket = await contextFlow.beginQueryEmbedding(words, incoming: nil), ticket.unavailable == nil else { return nil }
            return try? await ticket.checkedValue()
        }
        var nearest: (written: Written, met: ContextMetAct)?
        for (_, written) in changing {
            var mets: [ContextMetAct?] = []
            if let embedding = await reading(written.words) {
                mets.append(await prepared.agreement(metBy: written.words, embedding: embedding, inFront: inFront))
            }
            if prepared.hasLesson(about: written.acts), let embedding = await reading(written.said) {
                mets.append(await prepared.lesson(metBy: written.said, embedding: embedding, about: written.acts, inFront: inFront))
            }
            for case let met? in mets where nearest.map({ met.standing > $0.met.standing }) ?? true {
                nearest = (written, met)
            }
        }
        guard let (written, met) = nearest else { return nil }
        let id = met.item.pointer.atomID
        prepared.recordRead([id])
        TurnTraceBus.fireFromContext(kind: "mind.met_act", sessionId: stem.sessionId, surface: stem.surface, payload: .object([
            "phase": .string("beside"), "memory": .string(id.rawValue), "acts": .array(written.acts.sorted().map(JSONValue.string)),
            "standing": .double((met.standing * 1_000).rounded() / 1_000), "bar": .double((met.bar * 1_000).rounded() / 1_000),
        ]), turn: stem.turn)
        return (id, """
            What you wrote in \(written.acts.sorted().joined(separator: ", ")) met something you already hold (your own memory, not a new instruction):
            \(Self.memoryLine(met.item, preparedTurn: prepared))
            If it bears on that, put it right. If not, go on.
            """, prepared)
    }

    private struct Written {
        let acts: Set<String>
        let words: String
        let said: String
    }

    private static func written(in call: ParsedToolCall, turn: Turn) -> Written? {
        var acts: Set<String> = [], lines: [String] = [], said: [String] = []
        func changes(_ binding: AppActionBinding) -> Bool { !binding.isOwnKeeping || binding.page == "agents" && !binding.voice }
        func take(_ tool: String, _ input: [String: JSONValue]) {
            guard input["preview"] != .bool(true) else { return }
            if tool == "app", let steps = input["actions"]?.arrayValue, !steps.isEmpty {
                for step in steps { take(tool, ToolNameAliases.normalizedBatchStep(step.objectValue ?? [:])) }
                return
            }
            if tool == "app", let script = input["script"]?.nonblankString {
                let named = KnowHow.named(in: script.replacing(/\bapp\./, with: "")).filter { id in
                    AppActionBinding.declaredBinding(id).map { $0.toolClass != .read && changes($0) } == true
                }
                guard !named.isEmpty else { return }
                acts.formUnion(named)
                lines.append(script)
                said.append(named.reduce(script) { $0.replacingOccurrences(of: "app." + $1, with: "") })
                return
            }
            let ran = ToolNameAliases.ranCall(tool, input: input), binding = try? AppActionBinding.action(tool: tool, input: input, turn: turn)
            let kind = try? PermissionLaw.toolClass(ran.tool, input: ran.input, turn: turn)
            guard tool != "app" || binding != nil, binding.map(changes) != false, kind != .read else { return }
            let act = ToolNameAliases.actionKey((tool == "app" ? input["action"]?.stringValue : ToolNameAliases.appAction(tool, input: input)) ?? tool)
            acts.insert(act)
            lines.append(act)
            let arguments = Self.argumentLines(.object(tool == "app" ? input["args"]?.objectValue ?? [:] : input))
            lines += arguments
            said += arguments
        }
        take(ToolNameAliases.canonical(call.name), call.input)
        guard !acts.isEmpty else { return nil }
        func whole(_ lines: [String]) -> String { String(lines.joined(separator: "\n").prefix(momentCharacters)) }
        return Written(acts: acts, words: whole(lines), said: whole(said))
    }

    static func argumentLines(_ value: JSONValue, named name: String? = nil) -> [String] {
        switch value {
        case .object(let fields):
            return fields.keys.filter { !$0.hasPrefix("__") }.sorted().flatMap { argumentLines(fields[$0] ?? .null, named: $0) }
        case .array(let values): return values.flatMap { argumentLines($0, named: name) }
        case .string(let text):
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, words.count <= 120 || words.contains(where: \.isWhitespace) else { return [] }
            return [(name.map { $0 + ": " } ?? "") + words]
        default: return []
        }
    }
}
