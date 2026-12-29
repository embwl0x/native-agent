import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbilityStore+Wakes.swift` | Recorded run origins, scheduled wake claims, what each unasked wake came to (ran, partial, refused, interrupted or failed) and the recent usage read from them |

extension AbilityStore {
    public enum WakeOrigin: String, Codable, Sendable { case schedule, signal }

    public enum RunSource: Sendable {
        case app
        case personTap
        case wake(part: String, origin: WakeOrigin, delivery: UUID)
    }

    enum WakeOutcome: String, Codable, Sendable {
        case ran, partial, refused, interrupted, failed

        init(_ receipt: JSONValue) {
            let effects = receipt.objectValue?["effects"], failed = ["failed", "error"].contains(receipt.objectValue?["status"]?.stringValue)
            switch AbilityStore.runOutcome(receipt) {
            case "refused" where !failed: self = .refused
            case "cut": self = .interrupted
            case "unconfirmed": self = .partial
            case _ where effects == .string("partial"): self = .partial
            case "ok": self = .ran
            default: self = effects == .string("occurred") ? .partial : .failed
            }
        }
    }

    private enum RunOrigin: String, Codable, Sendable {
        case agent, app, person, schedule, signal
    }

    private struct RunDetail: Codable, Sendable {
        let origin: RunOrigin?
        let wake: UUID?
        let effects: Experience.Effects
        var outcome: WakeOutcome?
    }

    public struct WakeUsage: Sendable {
        public fileprivate(set) var wakes = 0
        public fileprivate(set) var withEffects = 0
        public fileprivate(set) var unconfirmed = 0
        public fileprivate(set) var lastRunOrigin: String?
        fileprivate var outcomes: [WakeOutcome: Int] = [:]

        public init() {}

        public var counts: JSONValue {
            var counts: [String: JSONValue] = ["days": .int(Int64(ExperienceStore.detailHorizon / 86_400)), "wakes": .int(Int64(wakes)),
                "with_effects": .int(Int64(withEffects)), "unconfirmed": .int(Int64(unconfirmed))]
            for (outcome, count) in outcomes { counts[outcome.rawValue] = .int(Int64(count)) }
            return .object(counts)
        }

        public var line: String {
            var line = "Last \(Int(ExperienceStore.detailHorizon / 86_400)) days · \(wakes) recorded unasked wakes · \(withEffects) with effects"
            if unconfirmed > 0 { line += " · \(unconfirmed) unconfirmed" }
            for outcome in [WakeOutcome.partial, .refused, .interrupted, .failed] {
                if let count = outcomes[outcome] { line += " · \(count) \(outcome.rawValue)" }
            }
            return line
        }
    }

    package static let runDetailSource = "ability.accounting"
    package static let replayKind = "ability.replay"
    package static let replaysKept = 24
    private static let runDetailKind = "ability.run"
    private static let wakeRunDetailKind = "ability.wake_run"
    private static let wakeClaimDetailKind = "ability.wake_claim"

    private struct WakeClaim: Codable, Sendable {
        let clock: String
        let through: Date
        var wake: UUID?
    }

    public func claimScheduledWake(part: String, clock: String, through: Date, delivery: UUID) async throws -> Bool {
        let row = try JSONEncoder().encode(WakeClaim(clock: clock, through: through, wake: delivery))
        let written = try await ExperienceStore.at(dataRoot).note([.init(source: Self.runDetailSource, at: Date(), subject: part,
            kind: Self.wakeClaimDetailKind, row: row, once: "wake-claim:" + clock + "@" + String(through.timeIntervalSince1970))], durable: true)
        return written.first.flatMap { $0 } != nil
    }

    public func scheduledWakeClaimed(part: String, clock: String, at instant: Date) async throws -> Bool {
        let rows: [ExperienceStore.Detail]
        do {
            rows = try await ExperienceStore.at(dataRoot).recordedDetails(.init(sources: [Self.runDetailSource], subjects: [part],
                kinds: [Self.wakeClaimDetailKind])).items
        } catch CocoaError.fileReadNoSuchFile { return false }
        let decoder = JSONDecoder()
        return try rows.contains { row in
            let claim = try decoder.decode(WakeClaim.self, from: row.row)
            return claim.clock == clock && claim.through >= instant
        }
    }

    public func settleWake(part: String, origin: WakeOrigin, delivery: UUID, receipt: JSONValue) async throws {
        let inner = receipt.objectValue?["result"]
        let own = inner?.objectValue?["ability_run"] != nil ? inner ?? receipt : receipt
        try await noteRun(part, .init(origin: origin == .schedule ? .schedule : .signal, wake: delivery,
            effects: Self.runEffects(own.objectValue?["effects"]), outcome: WakeOutcome(own)), at: Date())
    }

    public func settleInterruptedWakes(before launch: Date) async throws {
        let claims: [ExperienceStore.Detail]
        do {
            claims = try await ExperienceStore.at(dataRoot).recordedDetails(.init(sources: [Self.runDetailSource],
                kinds: [Self.wakeClaimDetailKind])).items
        } catch CocoaError.fileReadNoSuchFile { return }
        for claim in claims where claim.at < launch {
            guard let wake = try JSONDecoder().decode(WakeClaim.self, from: claim.row).wake else { continue }
            try await noteRun(claim.subject, .init(origin: .schedule, wake: wake, effects: .unknown, outcome: .interrupted), at: Date())
        }
    }

    @concurrent public static func wakeUsage(dataRoot: URL, part: String? = nil, now: Date = Date()) async throws -> [String: WakeUsage] {
        let kinds = part == nil ? [wakeRunDetailKind] : [wakeRunDetailKind, runDetailKind]
        let rows: [ExperienceStore.Detail]
        do {
            rows = try await ExperienceStore.at(dataRoot).recordedDetails(.init(sources: [runDetailSource], subjects: part.map { [$0] },
                kinds: kinds, from: now.addingTimeInterval(-ExperienceStore.detailHorizon), through: now)).items
        } catch CocoaError.fileReadNoSuchFile { return [:] }
        let decoder = JSONDecoder()
        var latest: [String: Date] = [:]
        var usage: [String: WakeUsage] = [:]
        var wakes: [String: [UUID: (at: Date, effects: Experience.Effects, outcome: WakeOutcome?)]] = [:]
        for row in rows {
            let run = try decoder.decode(RunDetail.self, from: row.row)
            if let wake = run.wake, run.origin == .schedule || run.origin == .signal {
                let prior = wakes[row.subject]?[wake]
                let effects: Experience.Effects = if prior?.effects == .occurred || run.effects == .occurred { .occurred }
                    else if prior?.effects == .unknown || run.effects == .unknown { .unknown } else { .none }
                let outcome = prior.map { $0.at > row.at } == true ? prior?.outcome : run.outcome
                wakes[row.subject, default: [:]][wake] = (max(prior?.at ?? row.at, row.at), effects, outcome)
            }
            if run.outcome != .refused, row.at >= (latest[row.subject] ?? .distantPast) {
                latest[row.subject] = row.at
                usage[row.subject, default: .init()].lastRunOrigin = run.origin?.rawValue
            }
        }
        for (id, runs) in wakes {
            var read = usage[id] ?? .init()
            read.wakes = runs.count
            read.withEffects = runs.values.count { $0.effects == .occurred }
            read.unconfirmed = runs.values.count { $0.effects == .unknown }
            for outcome in runs.values.compactMap(\.outcome) { read.outcomes[outcome, default: 0] += 1 }
            usage[id] = read
        }
        return usage
    }

    func retainPartRun(_ id: String, turn: Turn?, fields: [String: JSONValue], at: Date, history: Data?) async throws {
        let recording = history.map { ExperienceStore.Detail(source: Self.runDetailSource, at: at, subject: id, kind: Self.replayKind, row: $0) }
        let origin: RunOrigin?
        switch turn?.abilityRunSource {
        case .wake(let part, _, _)? where part == id:
            if let recording { try await ExperienceStore.at(dataRoot).note([recording], keeping: [Self.replayKind: Self.replaysKept]) }
            return
        case .personTap?: origin = .person
        case .app?: origin = .app
        default: origin = turn.map { $0.personAct == nil ? .agent : .person }
        }
        try await noteRun(id, .init(origin: origin, wake: nil, effects: Self.runEffects(fields["effects"])), at: at, recording: recording)
    }

    private static func runEffects(_ reported: JSONValue?) -> Experience.Effects {
        switch reported {
        case .string("occurred")?, .string("partial")?: .occurred
        case .string("none")?: .none
        default: .unknown
        }
    }

    private func noteRun(_ id: String, _ detail: RunDetail, at: Date, recording: ExperienceStore.Detail? = nil) async throws {
        var rows = [ExperienceStore.Detail(source: Self.runDetailSource, at: at, subject: id,
            kind: detail.wake == nil ? Self.runDetailKind : Self.wakeRunDetailKind, row: try JSONEncoder().encode(detail),
            once: detail.wake.map { "wake-settled:" + $0.uuidString.lowercased() })]
        if let recording { rows.append(recording) }
        try await ExperienceStore.at(dataRoot).note(rows, durable: detail.wake != nil, keeping: [Self.replayKind: Self.replaysKept])
    }
}
