import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PartTrial.swift` | `PartTrial`: the trial judge over two version tallies, decidability and the candidate test; pure, no I/O |

public enum PartTrial {
    private static let minimumTurns = 4

    public struct Tally: Sendable, Equatable {
        public var uses: Int
        public var targetMisses: Int
        public var surprises: Int
        public var rounds: [Int: Int]
        public var heals: Int
        public private(set) var accountingGap: String?
        fileprivate var operation: Operation?

        public init(uses: Int, targetMisses: Int, surprises: Int, rounds: [Int: Int] = [:], heals: Int = 0) {
            (self.uses, self.targetMisses, self.surprises, self.rounds, self.heals) = (uses, targetMisses, surprises, rounds, heals)
        }

        public init(record: JSONValue?, heals: Int = 0) {
            guard let record else { self.init(uses: 0, targetMisses: 0, surprises: 0, heals: heals); return }
            do {
                let fields = try AbilityStore.accountingObject(record, field: "trial_tally")
                let counts = try AbilityStore.tallyCounters(fields, at: "trial_tally")
                self.init(uses: counts.uses, targetMisses: counts.misses, surprises: counts.surprises, rounds: counts.rounds, heals: heals)
                operation = Operation(fields, uses: counts.uses, rounds: counts.rounds)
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

    fileprivate struct Operation: Sendable, Equatable {
        let digest: String
        let turns: Int
        let measuredRounds: Int
        let asked: Int

        init?(_ fields: [String: JSONValue], uses: Int, rounds: [Int: Int]) {
            guard uses > 0, fields["ok"]?.exactIntegerValue == uses,
                  let operations = fields["operations"]?.objectValue, operations.count == 1,
                  let (digest, value) = operations.first, let operation = value.objectValue,
                  operation["completed"]?.exactIntegerValue == uses,
                  let asked = (operation["asked_judgment"] ?? .int(0)).exactIntegerValue, (0...uses).contains(asked),
                  let scope = operation["scope"], scope.objectValue?["calls"]?.arrayValue != nil,
                  scope.objectValue?["input_digest"]?.nonblankString != nil,
                  (try? scope.serializedSHA256()) == digest else { return nil }
            var remaining = uses, turns = 0
            for (round, count) in rounds where count > 0 {
                guard round > 0, count <= remaining / round else { return nil }
                remaining -= round * count
                turns += count
            }
            guard turns >= PartTrial.minimumTurns else { return nil }
            self.digest = digest
            self.turns = turns
            self.measuredRounds = uses - remaining
            self.asked = asked
        }
    }

    public struct Reading: Sendable, Equatable {
        public let lower: Double
        public let bar: Double
        public var clears: Bool { lower > bar }
    }

    public struct Effort: Sendable, Equatable {
        public let atMostRounds: Int
        public let keptTurns: Int
        public let trialTurns: Int
        public let share: Reading
        public let fewerRounds: Bool
    }

    public struct Verdict: Sendable, Equatable {
        public enum Outcome: String, Sendable { case kept, setAside = "set_aside", open }
        public let outcome: Outcome
        public let m0: Double?
        public let target: Reading?
        public let surprise: Reading?
        public let cost: Reading?
        public let effort: Effort?
        public let heals: Int
    }

    public static func verdict(trial: Tally, kept: Tally, clearWindow: Bool = true) -> Verdict {
        guard trial.valid, kept.valid, kept.uses > 0 else {
            return Verdict(outcome: .open, m0: nil, target: nil, surprise: nil, cost: nil, effort: nil, heals: trial.heals)
        }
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
        let effort = !worse && clearWindow ? effortReading(trial: trial, kept: kept) : nil
        return Verdict(outcome: outcome, m0: m0, target: target, surprise: surprise, cost: cost, effort: effort, heals: trial.heals)
    }

    private static func effortBaseline(_ kept: Tally) -> (operation: Operation, cutoff: Int, upper: Double)? {
        guard let operation = kept.operation, operation.measuredRounds > operation.turns else { return nil }
        let cutoff = (operation.measuredRounds - 1) / operation.turns
        guard let above = kept.above(Double(cutoff)) else { return nil }
        return (operation, cutoff, upperBound(hits: above.tries - above.hits, tries: above.tries))
    }

    private static func effortReading(trial: Tally, kept: Tally) -> Effort? {
        guard trial.surprises == 0, let baseline = effortBaseline(kept), let operation = trial.operation,
              operation.digest == baseline.operation.digest,
              Double(operation.asked) / Double(trial.uses) <= Double(baseline.operation.asked) / Double(kept.uses),
              let tried = trial.above(Double(baseline.cutoff)), let mean = trial.meanRounds, let prior = kept.meanRounds else { return nil }
        let share = Reading(lower: Expectation.lowerBound(hits: tried.tries - tried.hits, tries: tried.tries), bar: baseline.upper)
        return Effort(atMostRounds: baseline.cutoff, keptTurns: baseline.operation.turns, trialTurns: tried.tries,
                      share: share, fewerRounds: mean < prior && share.clears)
    }

    public static func effortCandidate(kept: Tally) -> (measured: Int, needed: Int)? {
        guard let baseline = effortBaseline(kept), let turns = needed(toClear: baseline.upper, limit: 10_000) else { return nil }
        return (baseline.operation.turns, max(minimumTurns, turns))
    }

    public static func needed(m0: Double, limit: Int = 10_000) -> Int? {
        guard m0.isFinite, m0 > 0 else { return nil }
        return needed(toClear: 1 - m0, limit: limit)
    }

    private static func needed(toClear bar: Double, limit: Int) -> Int? {
        func decides(_ n: Int) -> Bool { Expectation.lowerBound(hits: n, tries: n) > bar }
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
