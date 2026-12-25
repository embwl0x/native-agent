import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `EngineSleep+Reading.swift` | `NightReading`: the night's look at the agent's parts, as `mind.night` answers it |

public struct NightReading: DoorAnswer {
    let detail: String
    let since: String
    let through: String
    let partsSince: String
    let partsThrough: String
    let revision: String
    let silent: Bool
    let lessons: [String]
    let sameInput: [String]?
    let trials: [NightTrial]
    let faults: [NightFault]
    let candidates: [NightCandidate]
    let skipped: [String: Int]
    let gaps: [NightGap]
}

struct NightTally: Codable, Sendable {
    let uses: Int
    let targetMisses: Int
    let refused: Int?
    let surprises: Int
    let meanRounds: Double?

    init(_ tally: PartTrial.Tally) {
        refused = tally.refused > 0 ? tally.refused : nil
        (uses, targetMisses, surprises, meanRounds) = (tally.uses, tally.targetMisses, tally.surprises, tally.meanRounds)
    }
}

struct NightBound: Codable, Sendable {
    let lower: Double
    let bar: Double

    init(_ reading: PartTrial.Reading) { (lower, bar) = (reading.lower, reading.bar) }
}

struct NightEffort: Codable, Sendable {
    let input: String
    let keptMean: Double
    let trialMean: Double
    let atMostRounds: Int
    let share: NightBound
    let keptTurns: Int
    let trialTurns: Int
    let fewerRounds: Bool

    init(_ effort: PartTrial.Effort) {
        (input, keptMean, trialMean) = (String(effort.digest.prefix(8)), effort.keptMean, effort.trialMean)
        (atMostRounds, keptTurns, trialTurns, fewerRounds) = (effort.atMostRounds, effort.keptTurns, effort.trialTurns, effort.fewerRounds)
        share = NightBound(effort.share)
    }
}

struct NightTrial: Codable, Sendable {
    let part: String
    var verdict: String
    var missing: String?
    var kind: String?
    let version: String
    var kept: String?
    var opened: String?
    var trialRecord: NightTally?
    var keptRecord: NightTally?
    var m0: Double?
    var target: NightBound?
    var surprise: NightBound?
    var cost: NightBound?
    var effort: NightEffort?
    var heals: Int?
}

struct NightFault: Codable, Sendable {
    let id: String
    let title: String
    let words: String
    let asked: Bool
    let ability: String?
    let since: String?
    let nextCall: JSONValue?
    let steeredBy: [String]

    init(_ found: EngineSleep.FaultFinding) {
        id = found.fault.id
        title = found.fault.title
        words = found.fault.words
        asked = !found.unasked
        ability = found.fault.ability
        since = found.fault.since.map(NativeTimestampFormat.plainZulu)
        nextCall = found.fault.nextCall
        steeredBy = found.peers
    }
}

struct NightCandidate: Codable, Sendable {
    let part: String
    let reason: String
    let kind: String
    let version: String
    let uses: Int
    let misses: Int
    var meanRounds: Double?
    var corrected: Int?
    var measuredTurns: Int?
    var expectedTurns: Double?
    var neededTurns: Int?
    var lower: Double?
    var longRun: Double?
    var expectedUses: Int?
    var neededUses: Int?
}

struct NightGap: Codable, Sendable {
    let source: String
    var reason: String?
    var part: String?
    var reading: String?
    var unreadable: Int?
}

extension NightReading {
    init(since: Date, through: Date, _ found: EngineSleep.Findings) {
        detail = "Your parts overnight."
        self.since = NativeTimestampFormat.plainZulu(since)
        self.through = NativeTimestampFormat.plainZulu(through)
        partsSince = NativeTimestampFormat.plainZulu(EngineSleep.completedHour(since))
        partsThrough = NativeTimestampFormat.plainZulu(EngineSleep.completedHour(through))
        revision = found.revision ? "on" : "off"
        silent = EngineSleep.silent(found)
        lessons = found.lessons.map(EngineSleep.line) + found.asides
        sameInput = found.comparisons.isEmpty ? nil : found.comparisons.map(\.line)
        trials = found.trials.map(\.reading)
        faults = found.faults.map(NightFault.init)
        candidates = found.candidates
        skipped = found.skipped
        gaps = found.gaps
    }
}
