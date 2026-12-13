import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PartTrial.swift` | `PartTrial`: the trial judge over two version tallies, decidability and the candidate test; pure, no I/O |

public enum PartTrial {
    public struct Tally: Sendable, Equatable {
        public var uses: Int
        public var targetMisses: Int
        public var surprises: Int
        public var rounds: [Int: Int]
        public var heals: Int
        public private(set) var accountingGap: String?

        public init(uses: Int, targetMisses: Int, surprises: Int, rounds: [Int: Int] = [:], heals: Int = 0) {
            (self.uses, self.targetMisses, self.surprises, self.rounds, self.heals) = (uses, targetMisses, surprises, rounds, heals)
        }

        public init(record: JSONValue?, heals: Int = 0) {
            guard let record else { self.init(uses: 0, targetMisses: 0, surprises: 0, heals: heals); return }
            do {
                let fields = try AbilityStore.accountingObject(record, field: "trial_tally")
                let counts = try AbilityStore.tallyCounters(fields, at: "trial_tally")
                self.init(uses: counts.uses, targetMisses: counts.misses, surprises: counts.surprises, rounds: counts.rounds, heals: heals)
            } catch {
                self.init(uses: 0, targetMisses: 0, surprises: 0, heals: heals)
                accountingGap = error.localizedDescription
            }
        }

        public var meanRounds: Double? {
            guard valid else { return nil }
            let tries = rounds.values.reduce(0.0) { $0 + Double($1) }
            guard tries > 0 else { return nil }
            return rounds.reduce(0.0) { $0 + Double($1.key) * (Double($1.value) / tries) }
        }

        func above(_ mean: Double) -> (hits: Int, tries: Int)? {
            guard valid else { return nil }
            var hits = 0, tries = 0
            for (round, uses) in rounds {
                let (next, overflow) = tries.addingReportingOverflow(uses)
                guard !overflow else { return nil }
                tries = next
                if Double(round) > mean {
                    let (next, overflow) = hits.addingReportingOverflow(uses)
                    guard !overflow else { return nil }
                    hits = next
                }
            }
            return (hits, tries)
        }
        var valid: Bool {
            guard accountingGap == nil, uses >= 0, targetMisses >= 0, targetMisses <= uses, surprises >= targetMisses, heals >= 0 else { return false }
            var total = 0
            for (round, count) in rounds {
                let (next, overflow) = total.addingReportingOverflow(count)
                guard round >= 0, count >= 0, !overflow, next <= uses else { return false }
                total = next
            }
            return true
        }
    }

    public struct Reading: Sendable, Equatable {
        public let lower: Double
        public let bar: Double
        public var clears: Bool { lower > bar }
    }

    public struct Verdict: Sendable, Equatable {
        public enum Outcome: String, Sendable { case kept, setAside = "set_aside", open }
        public let outcome: Outcome
        public let m0: Double?
        public let target: Reading?
        public let surprise: Reading?
        public let cost: Reading?
        public let heals: Int
    }

    public static func verdict(trial: Tally, kept: Tally) -> Verdict {
        guard trial.valid, kept.valid, kept.uses > 0 else { return Verdict(outcome: .open, m0: nil, target: nil, surprise: nil, cost: nil, heals: trial.heals) }
        let m0 = Double(kept.targetMisses) / Double(kept.uses)
        let target = Reading(lower: Expectation.lowerBound(hits: trial.uses - trial.targetMisses, tries: trial.uses), bar: 1 - m0)
        let surprise = Reading(lower: Expectation.lowerBound(hits: trial.surprises, tries: trial.uses),
                               bar: upperBound(hits: kept.surprises, tries: kept.uses))
        let cost = kept.meanRounds.flatMap { mean -> Reading? in
            guard let own = kept.above(mean), let tried = trial.above(mean) else { return nil }
            return Reading(lower: Expectation.lowerBound(hits: tried.hits, tries: tried.tries), bar: upperBound(hits: own.hits, tries: own.tries))
        }
        let worse = surprise.clears || cost?.clears == true || trial.heals > 0
        let outcome: Verdict.Outcome = worse ? .setAside : target.clears ? .kept : .open
        return Verdict(outcome: outcome, m0: m0, target: target, surprise: surprise, cost: cost, heals: trial.heals)
    }

    public static func needed(m0: Double, limit: Int = 10_000) -> Int? {
        guard m0.isFinite, m0 > 0 else { return nil }
        func decides(_ n: Int) -> Bool { Expectation.lowerBound(hits: n, tries: n) > 1 - m0 }
        guard limit > 0, decides(limit) else { return nil }
        var low = 1, high = limit
        while low < high {
            let middle = low + (high - low) / 2
            if decides(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    static func upperBound(hits: Int, tries: Int) -> Double {
        1 - Expectation.lowerBound(hits: tries - min(max(0, hits), tries), tries: tries)
    }

    public static func rose(uses: Int, misses: Int, longRun: Double) -> Bool {
        Expectation.lowerBound(hits: misses, tries: uses) > longRun
    }
}
