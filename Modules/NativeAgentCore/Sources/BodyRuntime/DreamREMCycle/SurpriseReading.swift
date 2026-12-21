import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import MacNerves
// Blueprint: | `SurpriseReading.swift` | Read bounded settled traces, outcomes and owner evidence |

public struct SurpriseReading: Sendable {
    public enum Owner: Hashable, Sendable {
        case ability(String)
        case turnProgram(String?)
        case none
    }
    public enum Section: Int, CaseIterable, Sendable { case failures, organism, corrections, turnProgram }
    public struct Group: Sendable {
        public let section: Section
        public let owner: Owner
        public let kind: String
        public let count: Int?
        public let uses: Int?
        public let lines: [String]

        init(section: Section, owner: Owner, kind: String, count: Int?, uses: Int? = nil, lines: [String]) {
            (self.section, self.owner, self.kind, self.count, self.uses, self.lines) = (section, owner, kind, count, uses, lines)
        }
    }
    public struct Gap: Sendable, Equatable {
        public let source: String
        public let unreadable: Int?
        public let cause: String?

        init(source: String, unreadable: Int?, cause: String? = nil) {
            (self.source, self.unreadable, self.cause) = (source, unreadable, cause)
        }
    }
    public struct Timed: Sendable {
        enum Execution: Sendable, Equatable {
            case version(String), unknown, ambiguous

            func joined(with other: Self) -> Self { self == other ? self : .ambiguous }
        }

        public let owner: Owner
        public let kind: String
        public let at: Date
        let execution: Execution

        func versionKey(in versions: [String: JSONValue]) -> String? {
            let matches: [String]
            switch execution {
            case .version(let digest):
                matches = versions.keys.filter { $0.hasPrefix(digest + "@") }
            case .unknown:
                matches = versions.keys.filter { key in
                    guard let seen = versions[key]?.objectValue?["first_seen"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else { return false }
                    return seen <= at
                }
            case .ambiguous:
                return nil
            }
            return matches.count == 1 ? matches.first : nil
        }
    }
    public static let turnKinds = ["incomplete", "stopped", "repeated", "malformed", "healed"]
    static let slogRun = 3

    public internal(set) var groups: [Group] = []
    public internal(set) var surprises: [Timed] = []
    public internal(set) var uses: [Owner: Int] = [:]
    private(set) var turnRounds: [Owner: [Int: Int]] = [:]
    private var turnSurprises: [Owner: [String: Set<String>]] = [:]
    public internal(set) var gaps: [Gap] = []
    var sourceFailure: (any Error)?

    public func misses(_ owner: Owner) -> Int {
        if case .turnProgram = owner {
            return (turnSurprises[owner] ?? [:]).values.filter { !$0.subtracting(["corrected"]).isEmpty }.count
        }
        return groups.filter { $0.owner == owner && $0.kind != "corrected" }.reduce(0) { $0 + ($1.count ?? 0) }
    }
    public func surprisedUses(_ owner: Owner) -> Int { turnSurprises[owner]?.count ?? 0 }
    public func count(_ owner: Owner, kind: String) -> Int {
        groups.filter { $0.owner == owner && $0.kind == kind }.reduce(0) { $0 + ($1.count ?? 0) }
    }

    static let attributionLookback: TimeInterval = 86_400

    private static let traceKinds = [
        "tool.dispatch", "tool.dispatch.closed", "turn.terminal", "turn.cancelled", "turn.failed",
        "turn.observation", "turn.part.recovered", "turn.part.helper",
    ]

    struct Capture: Sendable {
        let since: Date
        let through: Date
        let unboundedUpper: Bool
        let detailSeq: Int64
        let events: [TurnTraceEvent]
        let moments: [CorrectionMoment]
        let traceGap: Gap?
        let traceFailure: (any Error)?
        let correctionGap: Gap?
        let correctionFailure: (any Error)?

        func covers(since: Date, through: Date) -> Bool {
            since >= self.since && (self.unboundedUpper || through <= self.through)
        }

        func slice(dataRoot: URL, since: Date, through: Date, checkLateCommits: Bool) async -> SurpriseReading {
            let needsRefresh = checkLateCommits || through > self.through
            if let traceGap {
                if !unboundedUpper, !needsRefresh, since == self.since, through == self.through {
                    var reading = SurpriseReading()
                    reading.sourceFailure = traceFailure
                    reading.gaps.append(traceGap)
                    return reading
                }
                return await SurpriseReading.read(dataRoot: dataRoot, since: since, through: through)
            }
            let traceFrom = since.addingTimeInterval(-SurpriseReading.attributionLookback)
            var allEvents = events.filter { $0.ts >= traceFrom && $0.ts <= through }
            if needsRefresh {
                do {
                    let late = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(
                        .init(kinds: SurpriseReading.traceKinds, from: traceFrom, through: through, after: detailSeq)
                    )
                    if !late.isClean {
                        var reading = SurpriseReading()
                        reading.gaps.append(Gap(source: "turn_traces", unreadable: late.unreadable))
                        reading.sourceFailure = PersistenceCoreError.ioFailure(
                            "The turn record contains \(late.unreadable) unreadable details."
                        )
                        return reading
                    }
                    allEvents.append(contentsOf: late.events)
                } catch {
                    var reading = SurpriseReading()
                    reading.sourceFailure = error
                    reading.gaps.append(Gap(source: "turn_traces", unreadable: nil, cause: error.localizedDescription))
                    return reading
                }
            }
            var traces = TraceCollection(reading: SurpriseReading())
            do {
                try traces.collect(allEvents, since: since, through: through)
                traces.project()
            } catch {
                traces.reading.sourceFailure = error
                traces.reading.gaps.append(Gap(source: "turn_traces", unreadable: nil, cause: error.localizedDescription))
                return traces.reading
            }
            if needsRefresh || unboundedUpper || (correctionGap != nil && (since > self.since || through < self.through)) {
                do {
                    let freshMoments = try await MemoryStore.correctionMoments(dataRoot: dataRoot, since: since, through: through)
                    traces.attribute(freshMoments)
                } catch {
                    traces.reading.sourceFailure = error
                    traces.reading.gaps.append(Gap(source: "correction_ledger", unreadable: nil, cause: error.localizedDescription))
                }
                return traces.reading
            }
            if let correctionGap {
                traces.reading.sourceFailure = correctionFailure
                traces.reading.gaps.append(correctionGap)
                return traces.reading
            }
            traces.attribute(moments.filter { $0.at > since && $0.at <= through })
            return traces.reading
        }
    }

    static func capture(dataRoot: URL, since: Date, through: Date, unboundedUpper: Bool = false) async -> Capture {
        let detailSeq: Int64
        let read: TraceRead
        do {
            let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
            detailSeq = try await ExperienceStore.at(lane.resolvedDataRoot()).lastDetailSeq() ?? 0
            let upperSeq: Int64? = detailSeq < Int64.max ? detailSeq + 1 : nil
            read = try await lane.events(
                .init(
                    kinds: traceKinds,
                    from: since.addingTimeInterval(-attributionLookback),
                    through: unboundedUpper ? nil : through,
                    before: upperSeq
                )
            )
        } catch {
            return Capture(
                since: since, through: through, unboundedUpper: unboundedUpper, detailSeq: 0, events: [], moments: [],
                traceGap: Gap(source: "turn_traces", unreadable: nil, cause: error.localizedDescription),
                traceFailure: error, correctionGap: nil, correctionFailure: nil
            )
        }
        if !read.isClean {
            return Capture(
                since: since, through: through, unboundedUpper: unboundedUpper, detailSeq: detailSeq, events: [], moments: [],
                traceGap: Gap(source: "turn_traces", unreadable: read.unreadable),
                traceFailure: PersistenceCoreError.ioFailure("The turn record contains \(read.unreadable) unreadable details."),
                correctionGap: nil, correctionFailure: nil
            )
        }
        if unboundedUpper {
            return Capture(
                since: since, through: through, unboundedUpper: true, detailSeq: detailSeq, events: read.events, moments: [],
                traceGap: nil, traceFailure: nil, correctionGap: nil, correctionFailure: nil
            )
        }
        do {
            let moments = try await MemoryStore.correctionMoments(dataRoot: dataRoot, since: since, through: through)
            return Capture(
                since: since, through: through, unboundedUpper: false, detailSeq: detailSeq, events: read.events, moments: moments,
                traceGap: nil, traceFailure: nil, correctionGap: nil, correctionFailure: nil
            )
        } catch {
            return Capture(
                since: since, through: through, unboundedUpper: false, detailSeq: detailSeq, events: read.events, moments: [],
                traceGap: nil, traceFailure: nil,
                correctionGap: Gap(source: "correction_ledger", unreadable: nil, cause: error.localizedDescription),
                correctionFailure: error
            )
        }
    }

    static func read(
        dataRoot: URL, since: Date, through: Date, capture: Capture?, checkLateCommits: Bool = true
    ) async -> SurpriseReading {
        if let capture, capture.covers(since: since, through: through) {
            return await capture.slice(dataRoot: dataRoot, since: since, through: through, checkLateCommits: checkLateCommits)
        }
        return await read(dataRoot: dataRoot, since: since, through: through)
    }

    public static func read(dataRoot: URL, since: Date, through: Date) async -> SurpriseReading {
        await capture(dataRoot: dataRoot, since: since, through: through)
            .slice(dataRoot: dataRoot, since: since, through: through, checkLateCommits: false)
    }

    private struct TraceCollection {
        struct FailureKey: Hashable { let action, code: String }
        struct Heal: Hashable { let turn, digest: String }
        struct Call: Equatable { let action: String; let arguments: String?; let part: String? }
        struct Slog: Hashable { let turn, part: String }
        struct Nest: Hashable { let turn, call: String }
        var reading: SurpriseReading
        var failures: [FailureKey: (count: Int, reason: String)] = [:]
        var helper: [String: String] = [:]
        var parts: [String: [String: Timed.Execution]] = [:]
        var sealed = Set<String>()
        var failedUnder: [Nest: Set<String>] = [:]
        var surprised: [String: Set<String>] = [:]
        var heals = Set<Heal>()
        var settled: [(turn: String, session: String?, at: Date, inWindow: Bool)] = []
        var roundsByTurn: [String: Int] = [:]
        var streak: [String: (call: Call, length: Int, execution: Timed.Execution)] = [:]
        var slogged = Set<Slog>()
        var counted = Set<String>()

        mutating func collect(_ events: [TurnTraceEvent], since: Date, through: Date) throws {
            for event in events {
                guard let fields = event.payload.objectValue else { throw malformed(event, field: "payload") }
                guard fields["receipt"]?.objectValue?["preview"] != .bool(true) else { continue }
                let inWindow = event.ts > since && event.ts <= through
                switch event.kind {
                case "turn.part.helper":
                    guard let digest = fields["version"]?.stringValue else { throw malformed(event, field: "version") }
                    if helper[event.turnId] == nil { helper[event.turnId] = digest }
                case "tool.dispatch.closed":
                    sealed.insert(event.turnId)
                case "tool.dispatch":
                    guard let action = fields["receipt"]?.objectValue?["action"]?.stringValue else {
                        throw malformed(event, field: "receipt.action")
                    }
                    if fields["phase"] == .string("end") {
                        recordDispatch(event, fields: fields, action: action, inWindow: inWindow)
                    }
                    guard fields["status"] == .string("failed") else { continue }
                    let own = fields["failure_code"]?.stringValue ?? fields["code"]?.stringValue
                    let code = own ?? "unlabelled failure"
                    let nested = fields["receipt"]?.objectValue?["id"]?.stringValue
                        .flatMap { failedUnder.removeValue(forKey: Nest(turn: event.turnId, call: $0)) } ?? []
                    if let parent = fields["parentId"]?.stringValue {
                        failedUnder[Nest(turn: event.turnId, call: parent), default: []].formUnion(nested.union([code]))
                    }
                    let inherited = !nested.isEmpty
                        && own.map { nested.contains($0) || ChatToolOutcome.genericFailureCodes.contains($0) } ?? true
                    guard inWindow, !inherited else { continue }
                    let key = FailureKey(action: action, code: code)
                    if let failure = failures[key] { failures[key] = (failure.count + 1, failure.reason) }
                    else {
                        var reasons: [String] = []
                        for field in ["reason", "error", "detail", "errorDetail"] {
                            if let reason = fields[field]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !reason.isEmpty, !reasons.contains(reason) { reasons.append(reason) }
                        }
                        let reason = reasons.isEmpty ? "No reason recorded" : reasons.joined(separator: "; ")
                        let path = fields["argument_path"]?.stringValue.map { " (argument: \($0))" } ?? ""
                        failures[key] = (1, reason + path)
                    }
                case "turn.observation":
                    guard let reason = fields["reason"]?.stringValue else { throw malformed(event, field: "reason") }
                    if ["reply_repeated_block", "reply_repeated_action"].contains(reason) { surprised[event.turnId, default: []].insert("repeated") }
                    if reason == "malformed_call" { surprised[event.turnId, default: []].insert("malformed") }
                case "turn.part.recovered":
                    if inWindow, fields["helperFailure"] != .bool(true), let from = fields["fromDigest"]?.stringValue {
                        heals.insert(Heal(turn: event.turnId, digest: from))
                    }
                default:
                    if inWindow, event.kind == "turn.terminal", let count = fields["providerRoundCount"] {
                        guard case .int(let value) = count, let rounds = Int(exactly: value), rounds >= 0 else {
                            throw malformed(event, field: "providerRoundCount")
                        }
                        roundsByTurn[event.turnId] = rounds
                    }
                    let status = fields["status"]?.stringValue ?? ""
                    if event.kind == "turn.cancelled" || status == "stopped" { surprised[event.turnId, default: []].insert("stopped") }
                    if event.kind == "turn.failed" || ["interrupted", "failed"].contains(status) {
                        surprised[event.turnId, default: []].insert("incomplete")
                    }
                    sealed.insert(event.turnId)
                    settled.append((event.turnId, event.sessionId, event.ts, inWindow))
                }
            }
        }

        mutating func recordDispatch(_ event: TurnTraceEvent, fields: [String: JSONValue], action: String, inWindow: Bool) {
            let result = fields["receipt"]?.objectValue?["resultReceipt"]?.objectValue
            let run = result?["ability_run"] ?? result?["result"]?.objectValue?["ability_run"]
            let id = run?.objectValue?["id"]?.nonblankString
            let part = ToolNameAliases.authoredTool(action) ?? id
            let execution: Timed.Execution
            if let version = run?.objectValue?["version"]?.nonblankString, id == part {
                execution = .version(version)
            } else {
                execution = run == nil ? .unknown : .ambiguous
            }
            let turn = event.turnId
            if let part {
                if !sealed.contains(turn) {
                    let prior = parts[turn]?[part]
                    parts[turn, default: [:]][part] = prior?.joined(with: execution) ?? execution
                }
                if inWindow { reading.uses[.ability(part), default: 0] += 1 }
            }
            guard fields["parentId"] == nil else { return }
            let call = Call(action: action, arguments: fields["args"]?.stringValue, part: part)
            let prior = streak[turn].flatMap { $0.call == call ? $0 : nil }
            let length = (prior?.length ?? 0) + 1
            let ran = prior?.execution.joined(with: execution) ?? execution
            streak[turn] = (call, length, ran)
            if length == SurpriseReading.slogRun, call.arguments != nil, let part,
               slogged.insert(Slog(turn: turn, part: part)).inserted, inWindow {
                reading.surprises.append(Timed(owner: .ability(part), kind: "slog", at: event.ts, execution: ran))
            }
        }

        mutating func project() {
            let failed = failures.sorted {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                if $0.key.action != $1.key.action { return $0.key.action < $1.key.action }
                return $0.key.code < $1.key.code
            }
            for (key, value) in failed {
                let owner: Owner = ToolNameAliases.authoredTool(key.action).map { Owner.ability($0) } ?? Owner.none
                reading.groups.append(.init(section: .failures, owner: owner, kind: "failed", count: value.count, uses: reading.uses[owner],
                    lines: ["\(key.action) [\(key.code)] ×\(value.count): \(value.reason)"]))
            }
            var turnCounts: [Owner: [String: Int]] = [:]
            for turn in settled where turn.inWindow && counted.insert(turn.turn).inserted {
                let owner = Owner.turnProgram(helper[turn.turn])
                reading.uses[owner, default: 0] += 1
                if let rounds = roundsByTurn[turn.turn] { reading.turnRounds[owner, default: [:]][rounds, default: 0] += 1 }
                let kinds = surprised[turn.turn] ?? []
                if !kinds.isEmpty { reading.turnSurprises[owner, default: [:]][turn.turn] = kinds }
                for kind in kinds { turnCounts[owner, default: [:]][kind, default: 0] += 1 }
            }
            for heal in heals {
                let owner = Owner.turnProgram(heal.digest)
                turnCounts[owner, default: [:]]["healed", default: 0] += 1
                if counted.contains(heal.turn), helper[heal.turn] == heal.digest {
                    reading.turnSurprises[owner, default: [:]][heal.turn, default: []].insert("healed")
                }
            }
            let phrases = ["incomplete": "ended incomplete or failed", "stopped": "were stopped", "repeated": "repeated a block or action",
                           "malformed": "made a malformed call", "healed": "needed the turn part healed"]
            for (owner, counts) in turnCounts.sorted(by: { SurpriseReading.order($0.key) < SurpriseReading.order($1.key) }) {
                for kind in SurpriseReading.turnKinds where (counts[kind] ?? 0) > 0 {
                    let count = counts[kind] ?? 0, uses = reading.uses[owner]
                    let share = uses.map { "\(count) of \($0) turns" } ?? "\(count) turns"
                    reading.groups.append(.init(section: .turnProgram, owner: owner, kind: kind, count: count, uses: uses,
                        lines: ["Turn program: \(share) \(phrases[kind] ?? kind)."]))
                }
            }
        }

        mutating func attribute(_ moments: [CorrectionMoment]) {
            var corrected: [Owner: Int] = [:]
            for moment in moments {
                let before = settled.filter { $0.session != nil && $0.session == moment.session && $0.at < moment.at }.max { $0.at < $1.at }
                guard let turn = before?.turn, let settledAt = before?.at else { corrected[Owner.none, default: 0] += 1; continue }
                let ran = parts[turn] ?? [:]
                if ran.isEmpty {
                    let owner = Owner.turnProgram(helper[turn])
                    corrected[owner, default: 0] += 1
                    if counted.contains(turn) { reading.turnSurprises[owner, default: [:]][turn, default: []].insert("corrected") }
                }
                for (part, execution) in ran.sorted(by: { $0.key < $1.key }) {
                    corrected[.ability(part), default: 0] += 1
                    reading.surprises.append(Timed(owner: .ability(part), kind: "corrected", at: settledAt, execution: execution))
                }
            }
            for (owner, count) in corrected.sorted(by: { SurpriseReading.order($0.key) < SurpriseReading.order($1.key) }) {
                reading.groups.append(.init(section: .corrections, owner: owner, kind: "corrected", count: count, uses: reading.uses[owner], lines: []))
            }
        }

        private func malformed(_ event: TurnTraceEvent, field: String) -> PersistenceCoreError {
            .ioFailure("\(event.kind) for turn \(event.turnId) has no readable \(field); repair its retained detail before learning from it.")
        }
    }

    static func order(_ owner: Owner) -> String {
        switch owner {
        case .ability(let id): "0" + id
        case .turnProgram(let digest): "1" + (digest ?? "")
        case .none: "2"
        }
    }

    func dreamBlock() -> String {
        DreamSurprises.block(sections: Section.allCases.map { section -> (heading: String?, lines: [String]) in
            let present = groups.filter { $0.section == section && !$0.lines.isEmpty }
            guard section == .failures else { return (heading: nil, lines: present.flatMap(\.lines)) }
            let failed = present.filter { $0.kind == "failed" }
            return (heading: failed.isEmpty ? nil : "Failed calls (by action and code):",
                    lines: present.filter { $0.kind != "failed" }.flatMap(\.lines) + failed.prefix(8).flatMap(\.lines))
        })
    }
}
