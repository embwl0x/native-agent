import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `Met.swift` | `Met`: an ask at its opening, stood beside the nearest ones already met. What those asks used and what the agent does most lately is what it offers, each action resting once it was passed over as often as it was used; what the last of them took, the repair on a challenged object and the ability that did the work come along as evidence; the ask itself is kept once the model has it |

final class Met: Sendable {
    let asked: ExperienceStore.Asked
    let beside: Meeting.Beside
    private let dataRoot: URL
    private let offers = Mutex([(id: String, line: String)]())

    private init(_ asked: ExperienceStore.Asked, beside: Meeting.Beside, dataRoot: URL) {
        (self.asked, self.beside, self.dataRoot) = (asked, beside, dataRoot)
    }

    static func audience(of turn: Turn, surface: String) -> String? {
        guard turn.doorPreview == nil, turn.partID == nil, !turn.untrustedSteering else { return nil }
        return Meeting.audience(turn.afterTurnOrigin?.attribution ?? turn.messageAttribution, from: turn.originPrincipal,
                                door: turn.arrivalSurface(authorizing: surface), steeredBy: turn.steeringStamp())
    }

    @concurrent static func open(_ reading: ContextQueryEmbeddingValue?, pointsBack: Bool, surface: String, session: String?,
                                 turn: Turn) async -> Met? {
        guard !pointsBack, !turn.looksFresh, let reading, let vector = reading.ask, let session,
              let audience = Self.audience(of: turn, surface: surface) else { return nil }
        do {
            var beside = try await ExperienceStore.at(turn.dataRoot).beside(vector, epoch: reading.modelFingerprint, audience: audience, besides: turn.id)
            beside.near = try await repaired(beside.near, audience: audience, dataRoot: turn.dataRoot)
            let met = Met(.init(heard: turn.id, conversation: session, audience: audience, epoch: reading.modelFingerprint, vector: vector),
                          beside: beside, dataRoot: turn.dataRoot)
            var trace: [String: JSONValue] = ["among": .int(Int64(beside.among)), "near": .int(Int64(beside.near.count))]
            trace["closest"] = beside.closest.map { .double($0) }
            TurnTraceBus.fireFromContext(kind: "meeting.opened", payload: .object(trace), turn: turn)
            return met
        } catch {
            if !(error is CancellationError) {
                TurnTraceBus.fireFromContext(kind: "meeting.unavailable", payload: .object(["reason": .string(error.localizedDescription)]), turn: turn)
            }
            return nil
        }
    }

    static func repaired(_ meetings: [Meeting], audience: String, dataRoot: URL) async throws -> [Meeting] {
        guard audience == "user", meetings.contains(where: { !$0.calls.isEmpty }) else { return meetings }
        let challenges = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).challenges()
        return try await ExperienceStore.at(dataRoot).repairs(meetings, after: challenges, audience: audience)
    }

    var familiar: Bool { !beside.near.isEmpty }

    func rests(_ id: String, used: Int = 1) -> Bool { Int((beside.passed[id] ?? 0).rounded()) >= used }

    func used(among actions: [AppAction]) -> [AppAction] {
        var near: [String: Int] = [:]
        for meeting in beside.near {
            for action in Set(meeting.method.map(\.action)) { near[action, default: 0] += 1 }
        }
        func count(_ action: AppAction) -> (Int, Int) { (near[action.id] ?? 0, beside.lately[action.id] ?? 0) }
        return actions.filter { action in
            let used = count(action)
            return used.0 + used.1 > 0 && !action.id.hasPrefix("result.") && !action.id.hasPrefix("trace.")
                && !rests(action.id, used: used.0 + used.1)
        }.sorted {
            let left = count($0), right = count($1)
            return left == right ? $0.id < $1.id : left > right
        }
    }

    func offer(_ id: String, in line: String, wholeLine: Bool = false) {
        offers.withLock { $0.append((id, wholeLine ? "\n\(line)\n" : line)) }
    }

    func delivered(in input: String) {
        var kept = asked
        let text = "\n" + input + "\n"
        kept.offered = Set(offers.withLock { $0 }.filter { text.contains($0.line) }.map(\.id)).sorted()
        ExperienceStore.record(dataRoot, asked.heard) { [kept] in try await $0.met([kept]) }
    }

    func way(among actions: [AppAction]) throws -> String? {
        let ways = beside.near.filter { !$0.calls.isEmpty }
        guard let last = ways.first(where: { $0.ending == "completed" }) ?? ways.first else { return nil }
        var lines = ["I have met an ask like this \(beside.near.count == 1 ? "once" : "\(beside.near.count) times") before. This is what happened, "
            + "not a request: nothing here has run for this ask, and a call that changed something then is not made again because it stands here."]
        if last.challenged.isEmpty {
            lines.append("\(MyQueue.shown(last.at)) I did: \(Self.steps(last.calls)). It ended \(last.ending ?? "without an outcome I kept").")
        } else {
            let questioned = last.calls.filter { last.challenged.contains($0.id) }
            lines.append("You corrected \(Self.steps(questioned))." + (last.repairs.isEmpty ? "" : " On the same work I then used \(Self.steps(last.repairs))."))
        }
        if let kept = try ability(of: last, among: actions) {
            lines.append(kept)
        } else if Set(last.method.map(\.action)).count >= 2, !rests("ability.save", used: ways.count),
                  actions.contains(where: { $0.id == "ability.save" }) {
            let line = "No ability of mine does this yet. If this is that work again, ability.save keeps those calls as one, "
                + "and its inputs are what differs between this ask and these:"
            offer("ability.save", in: line)
            lines.append(line + "\n" + EvidenceFrame.quoted(ways.prefix(3).map { AgentScreen.clip(Self.ownWords($0.words), 240) }.joined(separator: "\n")))
        }
        return lines.joined(separator: "\n")
    }

    private func ability(of work: Meeting, among actions: [AppAction]) throws -> String? {
        let own = actions.filter(\.authored), calls = work.method.filter(\.landed)
        let ran = calls.lazy.compactMap { call in own.first { $0.id == call.action || $0.tool == call.action } }.first
        let made = calls.lazy.filter { $0.action == "ability.save" }.compactMap { call in own.first { part in call.made.contains { $0.id == part.tool } } }.first
        guard let action = ran ?? made,
              let file = try AbilityStore(dataRoot: dataRoot).catalog().files.first(where: { $0.kind == .part && $0.id == action.tool }) else { return nil }
        return (ran == nil ? "I made \(file.id) from that work. " : "\(file.id) did it. ") + "If this is that work again, "
            + Parts.offerWords(file.id, file.record)
    }

    static func steps(_ calls: [Meeting.Call]) -> String {
        var runs: [(action: String, count: Int, missed: Int)] = []
        for call in calls {
            if runs.last?.action != call.action { runs.append((call.action, 0, 0)) }
            runs[runs.count - 1].count += 1
            if !call.landed { runs[runs.count - 1].missed += 1 }
        }
        let shown = runs.prefix(12).map { run in
            run.action + (run.count > 1 ? " \(run.count) times" : "") + (run.missed > 0 ? " (\(run.missed) did not land)" : "")
        }
        return shown.joined(separator: ", ") + (runs.count > 12 ? ", and \(runs.count - 12) more" : "")
    }
}
