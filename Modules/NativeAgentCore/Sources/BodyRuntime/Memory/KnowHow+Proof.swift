import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
// Blueprint: | `KnowHow+Proof.swift` | Whether a lesson earns its place: how often the act it is about still failed that way on the agent's next attempt once the lesson had come, apart from the acts a hand answered, against the same kind of attempt where no lesson about that failure had: a next try after that failure against such tries, a turn's first against first ones. The failure that brought the lesson never counts against it, and with no attempt after it nothing is known; new words for it start their own count. It fell, it did not after enough tries to show it, or it is not known yet, as it stays until the tries without it hold that failure at least once; the agent decides what becomes of it |

extension KnowHow {
    struct Failure: Hashable, Sendable {
        let act: String
        let code: String
    }

    enum Trial: CaseIterable, Sendable { case again, first }

    struct Proof: Sendable {
        let lesson: String
        let failure: Failure
        let without: ExperienceStore.Tries
        let beside: ExperienceStore.Tries
        let earlier: Int
        var hand: String? = nil
        var trial = Trial.first

        var helped: Bool? {
            guard without.failed > 0 else { return nil }
            let expected = Expectation.withholding(tries: without.count, hits: without.count - without.failed)
            func shows(_ failed: Int) -> Bool {
                Expectation.stands(hits: beside.count - failed, tries: beside.count, cHit: expected, cMiss: 1 - expected).stands
            }
            return shows(beside.failed) ? true : shows(0) ? false : nil
        }

        var words: String {
            let kept = earlier == 0 ? "" : ", and I had written about it \(earlier == 1 ? "once" : "\(earlier) times") already"
            let verdict = switch helped { case true?: "it helps"; case false?: "it has not helped"; case nil: "not known yet" }
            return "\(failure.act) [\(failure.code)] failed \(beside.failed) of \(beside.count) \(trial == .again ? "next tries" : "times") \(hand == nil ? "with this beside me" : "in this hand"), "
                + "\(without.failed) of \(without.count) without: \(verdict)\(kept)"
        }
    }

    static func failure(in line: String) -> Failure? {
        guard let match = line.prefixMatch(of: /(\S+) \[([^\]]+)\] ×\d/) else { return nil }
        return Failure(act: ToolNameAliases.actionKey(String(match.output.1)), code: String(match.output.2))
    }

    static func mark(_ id: String, text: String) -> String {
        MemoryStorage.contextRecordID(id) + "@" + SHA256Hex.of(utf8: MemoryContext.normalizedText(text)).prefix(12)
    }

    static func proofs(dataRoot: URL, through: Date) async throws -> [String: Proof] {
        let written = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).dreamLessonsWritten().compactMap { row in
            failure(in: row.from).map {
                (id: MemoryStorage.contextRecordID(row.id), mark: mark(row.id, text: row.text), current: row.current, at: row.at, failure: $0)
            }
        }
        guard !written.isEmpty else { return [:] }
        let named = Set(written.map(\.failure.act))
        let tried = try await ExperienceStore.at(dataRoot).tried(through: through) { named.contains(ToolNameAliases.actionKey($0)) }.filter { $0.hand == nil }
        let acts = Dictionary(grouping: tried) { ToolNameAliases.actionKey($0.action) }
        let turns = acts.mapValues { acts in Dictionary(grouping: acts, by: \.turn).values.map { $0.sorted { $0.at < $1.at } } }
        let families = Dictionary(grouping: written, by: \.failure)
        return Dictionary(written.filter(\.current).map { lesson -> (String, Proof) in
            let family = families[lesson.failure] ?? [], ids = Set(family.map { $0.id + "@" })
            let wordings = Set((acts[lesson.failure.act] ?? []).flatMap(\.lessons).filter { $0.hasPrefix(lesson.id + "@") && $0 != lesson.mark })
            let trials = tallied(turns[lesson.failure.act] ?? [], code: lesson.failure.code, beside: { $0.lessons.contains(lesson.mark) },
                                kin: { act in act.lessons.contains { mark in ids.contains { mark.hasPrefix($0) } } })
            let trial: Trial = (trials.beside[.first]?.count ?? 0) > (trials.beside[.again]?.count ?? 0) ? .first : .again
            return (lesson.id, Proof(lesson: lesson.id, failure: lesson.failure, without: trials.without[trial] ?? .init(),
                                     beside: trials.beside[trial] ?? .init(), earlier: family.count { $0.at < lesson.at } + wordings.count, trial: trial))
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func tallied(_ turns: [[ExperienceStore.Tried]], code: String, beside: (ExperienceStore.Tried) -> Bool,
                               kin: (ExperienceStore.Tried) -> Bool) -> (without: [Trial: ExperienceStore.Tries], beside: [Trial: ExperienceStore.Tries]) {
        var without: [Trial: ExperienceStore.Tries] = [:], with: [Trial: ExperienceStore.Tries] = [:]
        for turn in turns {
            var before: ExperienceStore.Tried?, retried = false
            for act in turn {
                let trial: Trial = before?.code == code ? .again : .first
                let failed = act.code == code ? 1 : 0
                let counts = trial == .again ? !retried : before == nil
                if counts, beside(act) {
                    with[trial, default: .init()].count += 1
                    with[trial, default: .init()].failed += failed
                } else if counts, !kin(act) {
                    without[trial, default: .init()].count += 1
                    without[trial, default: .init()].failed += failed
                }
                if trial == .again { retried = true }
                before = act
            }
        }
        return (without, with)
    }
}
