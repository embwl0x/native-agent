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
        package private(set) var refused = 0
        var inputs: [Work: Sample] = [:]
        var byInput = false

        public init(uses: Int, targetMisses: Int, surprises: Int, rounds: [Int: Int] = [:], heals: Int = 0) {
            (self.uses, self.targetMisses, self.surprises, self.rounds, self.heals) = (uses, targetMisses, surprises, rounds, heals)
        }

        public init(record: JSONValue?, file: AbilityStore.File? = nil, heals: Int = 0) {
            guard let record else { self.init(uses: 0, targetMisses: 0, surprises: 0, heals: heals); return }
            do {
                let fields = try AbilityStore.accountingObject(record, field: "trial_tally")
                let counts = try AbilityStore.tallyCounters(fields, at: "trial_tally")
                let samples: [Work: Sample]? = try file.flatMap { file in
                    file.kind == .part ? try Sample.read(fields, file: file, rounds: counts.rounds) : nil
                }
                self.init(uses: counts.uses, targetMisses: counts.misses, surprises: counts.surprises, rounds: counts.rounds, heals: heals)
                refused = fields["refused"]?.exactIntegerValue ?? 0
                if let samples { byInput = true; inputs = samples }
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
                guard round >= 0, count >= 0, !overflow else { return false }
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

    public struct Effort: Sendable, Equatable {
        package let digest: String
        package let keptMean: Double
        package let trialMean: Double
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

        package var grounds: String? {
            switch outcome {
            case .kept: nil
            case .setAside:
                [surprise?.clears == true ? "surprise" : nil, cost?.clears == true ? "cost" : nil, heals > 0 ? "heals:\(heals)" : nil]
                    .compactMap { $0 }.joined(separator: ",")
            case .open: effort?.fewerRounds == true ? "effort" : nil
            }
        }
    }

    public static func verdict(trial: Tally, kept: Tally, clearWindow: Bool = true) -> Verdict {
        guard trial.valid, kept.valid, kept.uses > 0 else {
            return Verdict(outcome: .open, m0: nil, target: nil, surprise: nil, cost: nil, effort: nil, heals: trial.heals)
        }
        let pairs = matches(trial: trial, kept: kept)
        let byInput = trial.byInput || kept.byInput
        let target = improvement(trial: trial, kept: kept, pairs: pairs, byInput: byInput)
        let surprise = Reading(lower: Expectation.lowerBound(hits: trial.surprises, tries: trial.uses),
                               bar: upperBound(hits: kept.surprises, tries: kept.uses))
        func cost(_ current: Tally, _ before: Tally) -> Reading? {
            guard let mean = before.meanRounds, let own = before.above(mean), let tried = current.above(mean) else { return nil }
            return Reading(lower: Expectation.lowerBound(hits: tried.hits, tries: tried.tries), bar: upperBound(hits: own.hits, tries: own.tries))
        }
        let costReading = byInput ? pairs.filter { $0.now.clean && $0.before.clean }.compactMap { cost($0.now.measured, $0.before.measured) }
            .max { $0.lower - $0.bar < $1.lower - $1.bar } : cost(trial, kept)
        let worse = surprise.clears || costReading?.clears == true || trial.heals > 0
        let outcome: Verdict.Outcome = worse ? .setAside : target?.clears == true ? .kept : .open
        let efforts: [Effort] = !worse && clearWindow && trial.surprises == 0 ? pairs.compactMap(effortReading) : []
        let effort = efforts.first(where: \.fewerRounds) ?? efforts.first
        return Verdict(outcome: outcome, m0: target.map { 1 - $0.bar }, target: target, surprise: surprise, cost: costReading, effort: effort, heals: trial.heals)
    }

    private static func improvement(trial: Tally, kept: Tally, pairs: [Match], byInput: Bool) -> Reading? {
        let baseline = 1 - Double(kept.targetMisses) / Double(kept.uses)
        guard byInput else {
            return Reading(lower: Expectation.lowerBound(hits: trial.uses - trial.targetMisses, tries: trial.uses), bar: baseline)
        }
        var completed = 0, attempts = 0, expectedFaults = 0.0
        for pair in pairs where pair.before.faults > 0 || pair.before.completed > 0 {
            completed += pair.now.completed
            attempts += pair.now.total
            expectedFaults += Double(pair.now.total) * (Double(pair.before.faults) / Double(pair.before.total))
        }
        guard attempts > 0 else { return nil }
        let overall = Expectation.lowerBound(hits: trial.uses - trial.targetMisses, tries: trial.uses)
        let matched = Expectation.lowerBound(hits: completed, tries: attempts)
        return Reading(lower: min(overall, matched), bar: max(baseline, 1 - expectedFaults / Double(attempts)))
    }

    package static func missing(trial: Tally, kept: Tally) -> String? {
        guard trial.valid, kept.valid else { return "Its runs or the kept version's do not read, so nothing compares them." }
        guard kept.uses > 0 else { return "No confirmed completion or fault to compare against. A refusal alone decides nothing." }
        let reading = verdict(trial: trial, kept: kept)
        guard reading.outcome == .open else { return nil }
        if trial.byInput || kept.byInput {
            guard let target = reading.target else { return "No matching run against a completion or fault on the same verb and input." }
            return target.bar >= 1 ? "No fault to improve on for this work. Your judgment decides it."
                : "Completions on matching inputs have yet to show fewer faults."
        }
        guard let enough = needed(m0: Double(kept.targetMisses) / Double(kept.uses)) else {
            return kept.targetMisses > 0
                ? "The kept version missed only \(kept.targetMisses) of \(kept.uses) runs, so no practical number of clean runs would show this one better: "
                    + "your judgment decides it."
                : "The kept version never missed in \(kept.uses) runs, so clean runs cannot show this one better: your judgment decides it."
        }
        return trial.targetMisses == 0 ? "\(max(1, enough - trial.uses)) more clean runs would show it better."
            : "More clean runs: \(trial.targetMisses) of its \(trial.uses) missed so far."
    }

    private static func effortBaseline(_ kept: Sample) -> (turns: Int, cutoff: Int, upper: Double)? {
        guard kept.clean else { return nil }
        let turns = kept.rounds.values.reduce(0, +)
        let measured = kept.rounds.reduce(0) { $0 + $1.key * $1.value }
        guard turns >= minimumTurns, measured > turns else { return nil }
        let cutoff = (measured - 1) / turns
        guard let above = kept.measured.above(Double(cutoff)) else { return nil }
        return (turns, cutoff, upperBound(hits: turns - above.hits, tries: turns))
    }

    private static func effortReading(_ pair: Match) -> Effort? {
        let trial = pair.now, kept = pair.before
        guard trial.clean, let baseline = effortBaseline(kept),
              Double(trial.asked) / Double(trial.total) <= Double(kept.asked) / Double(kept.total),
              let tried = trial.measured.above(Double(baseline.cutoff)), tried.tries >= minimumTurns,
              let mean = trial.measured.meanRounds, let prior = kept.measured.meanRounds else { return nil }
        let share = Reading(lower: Expectation.lowerBound(hits: tried.tries - tried.hits, tries: tried.tries), bar: baseline.upper)
        return Effort(digest: pair.work.digest, keptMean: prior, trialMean: mean, atMostRounds: baseline.cutoff,
                      keptTurns: baseline.turns, trialTurns: tried.tries, share: share, fewerRounds: mean < prior && share.clears)
    }

    public static func effortCandidate(kept: Tally) -> (measured: Int, needed: Int, mean: Double, uses: Int)? {
        for sample in kept.inputs.values.sorted(by: { $0.run > $1.run }) {
            guard let baseline = effortBaseline(sample), let turns = needed(toClear: baseline.upper, limit: 10_000),
                  let mean = sample.measured.meanRounds else { continue }
            return (baseline.turns, max(minimumTurns, turns), mean, sample.total)
        }
        return nil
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
