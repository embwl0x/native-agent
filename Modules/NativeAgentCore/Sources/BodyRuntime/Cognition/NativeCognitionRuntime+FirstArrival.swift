import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+FirstArrival.swift` | Compare actual arrivals for a shared Desk wait, including work that finished while the item was blocked or the Mac was asleep |

extension NativeCognitionRuntime.CausalEdge {
    func concerns(_ trigger: DeskStep.CausalWait.Trigger) -> Bool {
        switch self {
        case .review: trigger.needsReview
        case .time: trigger.time != nil
        case .row: !trigger.rows.isEmpty
        case .desk(let changed): !changed.isDisjoint(with: trigger.targets)
        case .happening(let row):
            trigger.choices.contains {
                guard case .happening(let kind, let subject) = $0 else { return false }
                return row.happening?.kind == kind && row.happening?.subject == subject
            }
        case .ended, .note: false
        }
    }
}

extension NativeCognitionRuntime {
    func reviewEndings() async {
        let declarations = Set(pursuitCandidates.compactMap(MyQueue.causalEntry).compactMap { entry -> String? in
            guard let wait = entry.step.causalWait,
                  wait.trigger.choices.contains(where: { if case .settled(let id) = $0 { !id.hasPrefix("desk_") } else { false } }) else { return nil }
            return MyQueue.causalPrefix(entry.item.handle, wait)
        })
        if !declarations.isEmpty { await releaseCausalMoments(.review, only: declarations) }
    }

    func firstArrival(_ entry: MyQueue.Entry, wait: DeskStep.CausalWait, since: Date,
                      targets: [String: DeskItem], archive: [String: ArchiveRecord]) async throws -> (DeskStep.CausalWait.Trigger, CausalEdge)? {
        typealias Trigger = DeskStep.CausalWait.Trigger
        let store = ExperienceStore.at(dataRoot)
        let prefix = MyQueue.causalPrefix(entry.item.handle, wait)
        let once = prefix + SHA256Hex.of(utf8: wait.since)
        guard try await store.experience(Happening.id(once: once)) == nil else { return nil }
        let deadline = wait.trigger.time
        var first: (date: Date, trigger: Trigger, edge: CausalEdge)?
        for trigger in wait.trigger.choices {
            let at: Date
            let edge: CausalEdge
            switch trigger {
            case .first, .at: continue
            case .row(let shape):
                guard let row = try await committedRow(shape, entry: entry, since: since, afterRow: wait.sinceRow) else { continue }
                if shape.send != nil || shape.kind == .answer {
                    let key = shape.send == nil ? "decide" : "answer"
                    let history = try await store.recordedExperiences(.init(id: row.id), history: true).history
                    let ended = history?.objectValue?["owes"]?.objectValue?[key]?.arrayValue?.first {
                        $0.objectValue?["phase"]?.stringValue.flatMap(ObligationPhase.init(rawValue:))?.isSettled == true
                    }
                    guard let date = ended?.objectValue?["at"]?.stringValue.flatMap(DeskClock.parseISO) else { throw CocoaError(.fileReadCorruptFile) }
                    at = date
                } else {
                    guard let date = DeskClock.parseISO(row.at) else { continue }
                    at = date
                }
                edge = .row(row)
            case .happening(let kind, let subject):
                let matches = try await store.committedHappenings(matching: [(kind, subject, NativeTimestampFormat.fractionalZulu(since))])
                guard let row = matches.first(where: {
                    guard let event = $0.happening else { return false }
                    return !MyQueue.isCausalMoment(event) && event.canAnswer && !AgentConversationStore.carriesNoReply(event)
                }), let date = DeskClock.parseISO(row.at) else { continue }
                at = date
                edge = .happening(row)
            case .desk(let id):
                if let item = targets[id] {
                    guard try MyQueue.deskResult(item) != wait.baselines[id],
                          let date = (try? await DeskStore(dataRoot: dataRoot).firstChange(of: id, from: wait.baselines[id], since: since))
                            ?? DeskClock.parseISO(item.updatedAt) else { continue }
                    at = date
                } else if let old = archive[id], let date = DeskClock.parseISO(old.closedAt) {
                    at = date
                } else { continue }
                edge = .desk(changed: [id])
            case .settled(let id):
                if id.hasPrefix("desk_") {
                    guard let stamp = targets[id]?.closedAt ?? archive[id]?.closedAt, let date = DeskClock.parseISO(stamp) else { continue }
                    at = date
                    edge = .desk(changed: [id])
                } else if id.hasPrefix(Happening.retoldPrefix) {
                    guard let saved = try await store.returnBatch(id), let date = saved.ended else { continue }
                    at = date
                    edge = .ended(try await Attention.members(of: saved.batch, dataRoot: dataRoot))
                } else {
                    guard let row = try await store.experience(id), !row.isOpen, let date = DeskClock.parseISO(row.updatedAt ?? row.at) else { continue }
                    at = date
                    edge = .ended([row])
                }
            case .signal, .news:
                guard let note = entry.item.notes.first(where: {
                    guard $0.author == "system", let condition = $0.releaseCondition, let date = DeskClock.parseISO($0.ts), date > since else { return false }
                    switch trigger {
                    case .signal(let name): return condition == MyQueue.When.signal(name).stored
                    case .news(let topic): return condition == MyQueue.When.news(topic).stored
                    default: return false
                    }
                }), let date = DeskClock.parseISO(note.ts) else { continue }
                at = date
                edge = .note(note.text)
            }
            let after = at > since || (at == since && wait.sinceRow != nil && trigger.rows.contains(where: \.hearsWords))
            guard after, first.map({ at < $0.date }) != false else { continue }
            first = (at, trigger, edge)
        }
        if let first, deadline.map({ first.date <= $0 }) != false { return (first.trigger, first.edge) }
        if let deadline, try await MyQueue.firedTimeCause(entry, dataRoot: dataRoot) != nil { return (.at(deadline), .time) }
        return nil
    }
}
