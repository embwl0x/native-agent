import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AbilityStore+Accounting.swift` | Ability accounting, durable run evidence shared with repair, scheduled wake claims and learned input projection |

extension AbilityStore {
    public enum WakeOrigin: String, Codable, Sendable { case schedule, signal }

    public enum RunSource: Sendable {
        case personTap
        case wake(part: String, origin: WakeOrigin, delivery: UUID)
    }

    private enum RunOrigin: String, Codable, Sendable {
        case agent, person, schedule, signal
    }

    private struct RunDetail: Codable, Sendable {
        let origin: RunOrigin?
        let wake: UUID?
        let effects: Experience.Effects
    }

    public struct WakeUsage: Sendable {
        public static let didChange = Notification.Name("NativeAgent.AbilityStore.WakeUsageDidChange")

        public fileprivate(set) var wakes = 0
        public fileprivate(set) var withEffects = 0
        public fileprivate(set) var unconfirmed = 0
        public fileprivate(set) var lastRunOrigin: String?

        public init() {}

        public var counts: JSONValue {
            .object(["days": .int(Int64(ExperienceStore.detailHorizon / 86_400)), "wakes": .int(Int64(wakes)), "with_effects": .int(Int64(withEffects)),
                     "unconfirmed": .int(Int64(unconfirmed))])
        }

        public var line: String {
            var line = "Last \(Int(ExperienceStore.detailHorizon / 86_400)) days · \(wakes) recorded unasked wakes · \(withEffects) with effects"
            if unconfirmed > 0 { line += " · \(unconfirmed) unconfirmed" }
            return line
        }
    }

    private static let runDetailSource = "ability.accounting"
    private static let runDetailKind = "ability.run"
    private static let wakeRunDetailKind = "ability.wake_run"
    private static let wakeClaimDetailKind = "ability.wake_claim"

    private struct WakeClaim: Codable, Sendable {
        let clock: String
        let through: Date
    }

    public func claimScheduledWake(part: String, clock: String, through: Date) async throws -> Bool {
        let row = try JSONEncoder().encode(WakeClaim(clock: clock, through: through))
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
        var wakes: [String: [UUID: Experience.Effects]] = [:]
        for row in rows {
            let run = try decoder.decode(RunDetail.self, from: row.row)
            if let wake = run.wake, run.origin == .schedule || run.origin == .signal {
                let prior = wakes[row.subject]?[wake]
                let effects: Experience.Effects = if prior == .occurred || run.effects == .occurred { .occurred }
                    else if prior == .unknown || run.effects == .unknown { .unknown } else { .none }
                wakes[row.subject, default: [:]][wake] = effects
            }
            if row.at >= (latest[row.subject] ?? .distantPast) {
                latest[row.subject] = row.at
                usage[row.subject, default: .init()].lastRunOrigin = run.origin?.rawValue
            }
        }
        for (id, runs) in wakes {
            usage[id, default: .init()].wakes = runs.count
            usage[id, default: .init()].withEffects = runs.values.filter { $0 == .occurred }.count
            usage[id, default: .init()].unconfirmed = runs.values.filter { $0 == .unknown }.count
        }
        return usage
    }

    static func acceptedNames(_ shape: JSONValue?) -> Set<String> {
        var names: Set<String> = []
        if let fields = shape?.objectValue {
            for (key, value) in fields {
                if key == "properties", let accepted = value.objectValue { names.formUnion(accepted.keys) }
                names.formUnion(acceptedNames(value))
            }
        } else if let items = shape?.arrayValue {
            for item in items { names.formUnion(acceptedNames(item)) }
        }
        return names
    }

    @concurrent public func settleRun(id: String, version: String, receipt: JSONValue, input: JSONValue?, dependencySnapshot: JSONValue? = nil,
        turn: Turn?, at: Date = Date()) async -> JSONValue {
        return await settle {
            var fields = receipt.objectValue ?? [:]
            fields["ability_run"] = .object(["id": .string(id), "version": .string(version),
                "at": .string(NativeTimestampFormat.fractionalZulu(at))])
            do {
                let recorded = try Self.withLock {
                    let recorded = try accounting(id: id, turn: turn) {
                        if let snapshot = dependencySnapshot?.objectValue, try readFile(id: id, slot: .current) != nil,
                           let file = try [Slot.current, .previous].compactMap({ try readFile(id: id, slot: $0) }).first(where: { identity(
                               $0) == version }) {
                            let selected = version + "@" + String(file.metadata["version"]?.integer ?? 1)
                            let evidence = try readState()[id]?.objectValue?["runs"]?.objectValue?["versions"]?.objectValue?[selected]?.objectValue
                            let before = evidence?["dependencySnapshot"]?.objectValue ?? [:]
                            let sealed = file.metadata["candidate"]?.objectValue?["dependencyShapes"]?.objectValue ?? [:]
                            let changed = snapshot.keys.sorted().filter { action in
                                guard snapshot[action] != .null else { return false }
                                let prior = before[action].flatMap { $0 == .null ? nil : $0 } ?? sealed[action]
                                return prior != nil && prior != .null && prior != snapshot[action]
                            }
                            fields["dependencySnapshot"] = .object(snapshot)
                            if !changed.isEmpty {
                                fields["refreshed"] = .array(changed.map { action in
                                    let prior = before[action].flatMap { $0 == .null ? nil : $0 } ?? sealed[action]
                                    let added = Self.acceptedNames(snapshot[action]).subtracting(Self.acceptedNames(prior)).sorted().prefix(6)
                                    return .string("""
                                    refreshed: \(action) schema changed\(added.isEmpty ? "" : ", now also accepts " + added.joined(separator: ", ")); \
                                    this ability's statically readable calls still fit; computed arguments are checked at the door
                                    """)
                                })
                            }
                        }
                        let recorded = try recordRunEvidence(id: id, version: version, receipt: .object(fields), input: input, nativeSense: nil, turn: turn)
                        return (recorded.written, recorded)
                    }
                    if !recorded.written {
                        fields.removeValue(forKey: "refreshed"); fields.removeValue(forKey: "dependencySnapshot")
                    }
                    if let upgrade = recorded.upgrade {
                        fields["upgrade"] = .string(upgrade)
                    }
                    return recorded
                }
                if recorded.part {
                    do { try await retainPartRun(id, turn: turn, fields: fields, at: at) }
                    catch {
                        nativeLog("[ability] Recorded run detail unavailable for %@: %@", id, TurnSecretRedactor.redactText(error.localizedDescription))
                    }
                }
            } catch {
                fields.removeValue(forKey: "refreshed"); fields.removeValue(forKey: "dependencySnapshot")
                fields["accounting_error"] = .string(error.localizedDescription)
            }
            return .object(fields)
        }
    }

    private func retainPartRun(_ id: String, turn: Turn?, fields: [String: JSONValue], at: Date) async throws {
        let origin: RunOrigin?
        let wake: UUID?
        switch turn?.abilityRunSource {
        case .wake(let part, let source, let delivery)? where part == id:
            origin = source == .schedule ? .schedule : .signal
            wake = delivery
        case .personTap?:
            origin = .person
            wake = nil
        default:
            origin = turn.map { $0.personAct == nil ? .agent : .person }
            wake = nil
        }
        let reported = fields["effects"]?.stringValue.flatMap(ToolFailureError.Effects.init(rawValue:))
        let effects: Experience.Effects = switch reported {
        case .occurred?, .partial?: .occurred
        case .some(.none): .none
        default: .unknown
        }
        let detail = RunDetail(origin: origin, wake: wake, effects: effects)
        defer {
            if wake != nil { NotificationCenter.default.post(name: WakeUsage.didChange, object: nil) }
        }
        try await ExperienceStore.at(dataRoot).note([.init(source: Self.runDetailSource, at: at, subject: id,
            kind: wake == nil ? Self.runDetailKind : Self.wakeRunDetailKind, row: JSONEncoder().encode(detail))])
    }
    @discardableResult
    public func recordRun(id: String, version: String, receipt: JSONValue, input: JSONValue? = nil, nativeSense: JSONValue? = nil,
        turn: Turn?) throws -> String? {
        try accounting(id: id, turn: turn) {
            let recorded = try recordRunEvidence(id: id, version: version, receipt: receipt, input: input, nativeSense: nativeSense, turn: turn)
            return (recorded.written, recorded.upgrade)
        }
    }
    public func recordRounds(id: String, version: String, rounds: Int, turn: Turn?) throws {
        guard rounds >= 0 else { throw Self.failure("Accounting rounds must be nonnegative for \(id)@\(version).") }
        try accounting(id: id, turn: turn) {
            try Self.withLock {
                guard let current = try readFile(id: id, slot: .current) else { return (false, ()) }
                var state = try readState(), row = state[id]?.objectValue ?? [:], runs = row["runs"]?.objectValue ?? [:]
                var versions = runs["versions"]?.objectValue ?? [:]
                guard try [current, readFile(id: id, slot: .previous)].compactMap({ $0 }).contains(where: { versionKey($0) == version }),
                      case .object(var evidence)? = versions[version] else { return (false, ()) }
                let key = version, field = "state.\(id).runs.versions.\(key).rounds"
                var histogram = try Self.accountingObject(evidence["rounds"], field: field)
                histogram[String(rounds)] = .int(try Self.increment(histogram[String(rounds)], field: field + "." + String(rounds)))
                evidence["rounds"] = .object(histogram); versions[key] = .object(evidence)
                runs["versions"] = .object(versions); row["runs"] = .object(runs); state[id] = .object(row)
                try writeState(state, changedIDs: [id])
                return (true, ())
            }
        }
    }
    public static let surpriseKinds: Set<String> = ["corrected", "slog"]
    public struct SurpriseWindow: Codable, Sendable, Equatable {
        public struct Fold: Codable, Sendable, Equatable {
            public let part: String
            public let version: String
            public var counts: [String: Int]
            public init(part: String, version: String, counts: [String: Int]) {
                self.part = part; self.version = version; self.counts = counts
            }
        }
        public let since: Date
        public let through: Date
        public let folds: [Fold]
        public let unattributed: [String: Int]
        public init(since: Date, through: Date, folds: [Fold], unattributed: [String: Int]) {
            self.since = since; self.through = through; self.folds = folds; self.unattributed = unattributed
        }
    }
    private var surpriseWindowURL: URL { root.appendingPathComponent(".night-fold.json") }

    public func pendingSurpriseWindow() throws -> SurpriseWindow? {
        try Self.withLock {
            let bytes: Data
            do {
                try Self.checkPath(surpriseWindowURL)
                guard let info = try Self.fileStatus(surpriseWindowURL) else { return nil }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_size <= 8 * 1_024 * 1_024 else {
                    throw Self.failure("Prepared surprise window must be a bounded regular file.")
                }
                try VerifiedPath.confirmNoSymlink(surpriseWindowURL)
                bytes = try Data(contentsOf: surpriseWindowURL)
            } catch { throw repairFailure(source: surpriseWindowURL, detail: error.localizedDescription) }
            do {
                let window = try JSONDecoder().decode(SurpriseWindow.self, from: bytes)
                guard window.since < window.through, window.since.timeIntervalSince1970.isFinite, window.through.timeIntervalSince1970.isFinite,
                      Set(window.folds.map { [$0.part, $0.version] }).count == window.folds.count,
                      window.folds.allSatisfy({ !$0.part.isEmpty && !$0.version.isEmpty && !$0.counts.isEmpty
                          && $0.counts.allSatisfy { Self.surpriseKinds.contains($0.key) && $0.value > 0 } }),
                      window.unattributed.values.allSatisfy({ $0 > 0 }) else { throw Self.failure("Invalid prepared surprise window.") }
                return window
            } catch { throw repairFailure(source: surpriseWindowURL, detail: error.localizedDescription) }
        }
    }

    public func prepareSurpriseWindow(_ window: SurpriseWindow) throws {
        try Self.withLock {
            if let pending = try pendingSurpriseWindow() {
                guard pending == window else { throw repairFailure(source: surpriseWindowURL, detail: "Another window is still owed.") }
                return
            }
            do {
                try Self.checkPath(root)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let bytes = try JSONEncoder().encode(window)
                guard bytes.count <= 8 * 1_024 * 1_024 else { throw Self.failure("Prepared surprise window exceeds its byte bound.") }
                try DurableFiles.writeDataAtomicDurable(bytes, to: surpriseWindowURL)
            } catch { throw repairFailure(source: surpriseWindowURL, detail: error.localizedDescription) }
        }
    }

    public func finishSurpriseWindow(_ window: SurpriseWindow) throws {
        try Self.withLock {
            guard let pending = try pendingSurpriseWindow() else { return }
            guard pending == window else { throw repairFailure(source: surpriseWindowURL, detail: "The prepared window changed before settlement.") }
            do { try FileManager.default.removeItem(at: surpriseWindowURL) }
            catch { throw repairFailure(source: surpriseWindowURL, detail: error.localizedDescription) }
        }
    }
    public func recordSurprises(id: String, version: String, counts: [String: Int], since: Date, through: Date, turn: Turn?) throws {
        guard since < through, !counts.isEmpty, counts.allSatisfy({ Self.surpriseKinds.contains($0.key) && $0.value > 0 }) else {
            throw Self.failure("A surprise fold needs a forward window and positive counts of corrected or slog.")
        }
        try accounting(id: id, turn: turn) {
            try Self.withLock {
                var state = try readState(), row = state[id]?.objectValue ?? [:], runs = row["runs"]?.objectValue ?? [:]
                var versions = runs["versions"]?.objectValue ?? [:]
                var evidence = try Self.accountingObject(versions[version], field: "state.\(id).runs.versions.\(version)")
                guard !evidence.isEmpty else { throw Self.failure("The prepared surprise fold's run evidence is unavailable for \(id)@\(version).") }
                if let saved = evidence["surprise_through"] {
                    guard let end = saved.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else {
                        throw Self.failure("Invalid surprise watermark for \(id)@\(version).")
                    }
                    if through <= end { return (false, ()) }
                    guard since >= end else { throw Self.failure("Surprise fold overlaps a completed window for \(id)@\(version).") }
                }
                let field = "state.\(id).runs.versions.\(version).surprise"
                var surprise = try Self.accountingObject(evidence["surprise"], field: field)
                for (kind, count) in counts {
                    let prior: Int64
                    switch surprise[kind] {
                    case nil: prior = 0
                    case .int(let n)?: prior = n
                    default: throw Self.failure("Invalid surprise count at \(field).\(kind).")
                    }
                    let (next, overflow) = prior.addingReportingOverflow(Int64(count))
                    guard !overflow else { throw Self.failure("Surprise count overflow at \(field).\(kind).") }
                    surprise[kind] = .int(next)
                }
                evidence["surprise_through"] = .string(NativeTimestampFormat.plainZulu(through))
                evidence["surprise"] = .object(surprise); versions[version] = .object(evidence)
                runs["versions"] = .object(versions); row["runs"] = .object(runs); state[id] = .object(row)
                try writeState(state, changedIDs: [id])
                return (true, ())
            }
        }
    }
    public static let hoursKept: TimeInterval = 28 * 86_400
    public func versionKey(_ file: File) -> String {
        (identity(file) ?? file.bodyDigest) + "@" + String(file.metadata["version"]?.integer ?? 1)
    }
    public static let trialVerdicts = Set(TrialVerdict.allCases.map(\.rawValue))
    public static let trialDeciders: Set<String> = ["agent", "person", "stem"]
    public enum TrialChange: Sendable {
        case open(version: String, kept: String, why: String, keptTurns: JSONValue? = nil)
        case settingAside(version: String, why: String?)
        case reconcile(by: String)
        case judged(verdict: String, why: String? = nil)
        case baseline(version: String, kept: JSONValue)
    }
    @discardableResult
    public func changeTrial(id: String, _ change: TrialChange, turn: Turn?) throws -> JSONValue? {
        switch change {
        case .reconcile(let by):
            guard Self.trialDeciders.contains(by) else { throw Self.failure("A trial is decided by \(Self.trialDeciders.sorted().joined(separator: ", ")).") }
        case .judged(let verdict, let why):
            guard Self.trialVerdicts.contains(verdict) else { throw Self.failure("A trial closes as \(Self.trialVerdicts.sorted().joined(separator: ", ")).") }
            guard why == nil || verdict == "set_aside" else { throw Self.failure("A judged why belongs to a set aside, not \(verdict).") }
        case .open, .settingAside, .baseline: break
        }
        return try accounting(id: id, turn: turn) {
            try Self.withLock {
                var state = try readState(), row = state[id]?.objectValue ?? [:]
                let at = NativeTimestampFormat.plainZulu(Date())
                func write(_ value: JSONValue?) throws -> (written: Bool, value: JSONValue?) {
                    state[id] = .object(row)
                    try writeState(state, changedIDs: [id])
                    return (true, value)
                }
                if case .open(let version, let kept, let why, let keptTurns) = change {
                    guard row["trial"] == nil else { return (false, nil) }
                    var fields: [String: JSONValue] = ["version": .string(version), "kept": .string(kept), "why": .string(why), "opened": .string(at)]
                    fields["kept_turns"] = keptTurns
                    let trial = JSONValue.object(fields)
                    row["trial"] = trial
                    return try write(trial)
                }
                guard let open = row["trial"] else { return (false, nil) }
                guard case .object(var trial) = open, let version = trial["version"]?.stringValue else {
                    throw Self.failure("Invalid trial at state.\(id).trial.")
                }
                let aside = trial["aside"]?.objectValue
                func close(_ verdict: String, by: String, why: String? = nil) throws -> (written: Bool, value: JSONValue?) {
                    let closed: [JSONValue]
                    switch row["trials"] {
                    case nil: closed = []
                    case .array(let list)?: closed = list
                    default: throw Self.failure("Invalid trials at state.\(id).trials.")
                    }
                    trial.removeValue(forKey: "aside")
                    trial["closed"] = .string(at); trial["verdict"] = .string(verdict); trial["by"] = .string(by)
                    if verdict == "set_aside", let why = why.map(JSONValue.string) ?? aside?["why"] { trial["set_aside_why"] = why }
                    row.removeValue(forKey: "trial")
                    row["trials"] = .array(Array((closed + [.object(trial)]).suffix(CapabilityLifecycle.inputLimit)))
                    return try write(.object(trial))
                }
                switch change {
                case .open: return (false, nil)
                case .settingAside(let staged, let why):
                    var marker: [String: JSONValue] = ["version": .string(staged)]
                    if let why { marker["why"] = .string(why) }
                    trial["aside"] = .object(marker); row["trial"] = .object(trial)
                    return try write(.object(trial))
                case .reconcile(let by):
                    let current = try readFile(id: id, slot: .current).flatMap(identity)
                    let live = [current, try readFile(id: id, slot: .next).flatMap(identity)].compactMap { $0 }
                    let marked = aside?["version"]?.stringValue
                    guard live.contains(version) else { return try close(marked != nil && marked == current ? "set_aside" : "superseded", by: by) }
                    guard let marked, !live.contains(marked) else { return (false, nil) }
                    trial.removeValue(forKey: "aside"); row["trial"] = .object(trial)
                    return try write(.object(trial))
                case .judged(let verdict, let why):
                    return try close(verdict, by: "stem", why: why)
                case .baseline(let of, let kept):
                    guard version == of, trial["kept_turns"] == nil else { return (false, nil) }
                    trial["kept_turns"] = kept; row["trial"] = .object(trial)
                    return try write(.object(trial))
                }
            }
        }
    }
    func accounting<T>(id: String, turn: Turn?, _ write: () throws -> (written: Bool, value: T)) throws -> T {
        let recorded: (written: Bool, value: T)
        do { recorded = try write() }
        catch is CancellationError { throw CancellationError() }
        catch {
            let failure = error as? ToolFailureError
                ?? repairFailure(source: root.appendingPathComponent("state.json"), detail: error.localizedDescription)
            RepairOwed.owe(dataRoot, id: "abilities-accounting:" + UUID().uuidString.lowercased(), kind: .run,
                           cause: turn?.act.map { [$0] } ?? [], operation: "abilities.accounting",
                           owner: failure.owner ?? root.appendingPathComponent("state.json").path,
                           words: failure.message, nextCall: failure.nextCall)
            throw failure
        }
        if recorded.written { RepairOwed.settle(dataRoot, operation: "abilities.accounting", evidence: .init(source: "abilities/state.json", id: id)) }
        return recorded.value
    }
    private static let accountingReceiptKeys: Set<String> = [
        "status", "effects", "version", "calls", "error", "stopped", "refreshed",
        "reason", "reasons", "gate_reason", "not_run_status", "detail", "message",
        "checker", "remedy", "dispatch_receipt_id", "dependencySnapshot", "read", "hand_back"
    ]
    private func recordRunEvidence(id: String, version: String, receipt: JSONValue, input: JSONValue?, nativeSense: JSONValue?, turn: Turn?) throws -> (
        written: Bool,
        upgrade: String?,
        part: Bool) {
        return try Self.withLock {
            let files = try readFiles(id: id) { file -> (File, File?)? in
                guard let current = try file(.current) ?? nativeSense.map({
                    try File(id: id, kind: .sense, metadata: ["record": $0, "version": $0.objectValue?["version"] ?? .int(1)], body: "", pathExtension: "js")
                }) else { return nil }
                return (current, try file(.previous))
            }
            guard let (current, previous) = files else { return (false, nil, false) }
            let currentIdentity = identity(current), previousIdentity = previous.flatMap(identity)
            let file: File
            if currentIdentity == version { file = current }
            else if previousIdentity == version, let previous { file = previous }
            else { return (false, nil, false) }
            var state = try readState(), row = state[id]?.objectValue ?? [:]
            var runs = row["runs"]?.objectValue ?? [:], versions = runs["versions"]?.objectValue ?? [:]
            let currentKey = versionKey(current), previousKey = previous.map(versionKey)
            let selected = version + "@" + String(file.metadata["version"]?.integer ?? 1)
            let now: Date
            if let run = receipt.objectValue?["ability_run"] {
                guard let fields = run.objectValue, fields["id"] == .string(id), fields["version"] == .string(version),
                      let parsed = fields["at"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else {
                    throw Self.failure("Invalid run time for \(id)@\(version).")
                }
                now = parsed
            } else { now = Date() }
            let at = NativeTimestampFormat.fractionalZulu(now)
            var evidence = versions[selected]?.objectValue ?? [:]
            let outcome = Self.runOutcome(receipt)
            let field = "state.\(id).runs.versions.\(selected)"
            let priorCount = evidence["count"] ?? .int(0)
            let count = try Self.increment(priorCount, field: field + ".count")
            evidence["count"] = .int(count)
            let lastAt = try Self.runTime(evidence["last"]?.objectValue?["at"], field: field + ".last.at")
            if lastAt == nil || lastAt.map({ $0 <= now }) == true {
                evidence["last"] = .object(["outcome": .string(outcome), "at": .string(at)])
            }
            evidence[outcome] = .int(try Self.increment(evidence[outcome], field: field + "." + outcome))
            let hour = String(at.prefix(13))
            let horizon = String(NativeTimestampFormat.plainZulu(now.addingTimeInterval(-Self.hoursKept)).prefix(13))
            var hours = try Self.accountingObject(evidence["hours"], field: field + ".hours").filter { $0.key >= horizon }
            var bucket = try Self.accountingObject(hours[hour], field: field + ".hours." + hour)
            bucket[outcome] = .int(try Self.increment(bucket[outcome], field: field + ".hours.\(hour).\(outcome)"))
            hours[hour] = .object(bucket)
            evidence["hours"] = .object(hours)
            let firstAt = try Self.runTime(evidence["first_seen"], field: field + ".first_seen")
            if firstAt == nil || firstAt.map({ now < $0 }) == true { evidence["first_seen"] = .string(at) }
            let retainedReceipt: JSONValue = receipt.objectValue.map {
                .object($0.filter { Self.accountingReceiptKeys.contains($0.key) })
            } ?? receipt
            let fields = Self.redactedEvidence(retainedReceipt).objectValue ?? [:]
            if let snapshot = fields["dependencySnapshot"] { evidence["dependencySnapshot"] = snapshot }
            if file.kind == .sense, outcome == "ok", fields["read"] == .bool(true) {
                evidence["reads"] = .int(try Self.increment(evidence["reads"], field: field + ".reads"))
            }
            let witnessed: RepairDebt.AbilityRun
            if let input {
                let reached = fields["calls"]?.arrayValue ?? []
                let calls = reached.map {
                    JSONValue.object(($0.objectValue ?? [:]).filter { ["call", "line", "status", "effects"].contains($0.key) })
                }
                let inputDigest = SHA256Hex.of(try input.serializedData(pretty: false))
                let scope: JSONValue = .object([
                    "input_digest": .string(inputDigest),
                    "calls": .array(calls),
                ])
                let digest = SHA256Hex.of(try scope.serializedData(pretty: false))
                var operations = evidence["operations"]?.objectValue ?? [:], operation = operations[digest]?.objectValue ?? [:]
                operation["scope"] = scope
                operation["input_preview"] = .string(String(try Self.inputDescription(input).serialize(pretty: false).prefix(1024)))
                let result = outcome == "ok" ? "completed" : outcome
                operation[result] = .int(try Self.increment(operation[result], field: field + ".operations.\(digest)." + result))
                operation["at"] = .string(at); operation["last_run"] = .int(count); operation["last"] = .string(result)
                let returned = receipt.objectValue?["returned"]?.objectValue ?? receipt.objectValue?["result"]?.objectValue?["returned"]?.objectValue
                let fault = fields["error"]?.objectValue ?? fields["stopped"]?.objectValue
                let completed = outcome == "ok" && fields["effects"] != .string("unknown") && fields["effects"] != .string("partial")
                    && returned?["ok"] != .bool(false) && (returned?["status"] == nil || returned?["status"] == .string("ok"))
                witnessed = RepairDebt.AbilityRun(id: id, version: version, input: inputDigest, calls: reached,
                                                  fault: fault?["n"]?.integer, completed: completed)
                if let needs = returned?["needs_me"], needs != .null, needs != .bool(false) {
                    operation["asked_judgment"] = .int(try Self.increment(operation["asked_judgment"], field: field + ".operations.\(digest).asked_judgment"))
                }
                operations[digest] = .object(operation)
                if operations.count > CapabilityLifecycle.inputLimit {
                    operations = Dictionary(uniqueKeysWithValues: operations.sorted {
                        let lhs = $0.value.objectValue?["last_run"]?.integer ?? 0, rhs = $1.value.objectValue?["last_run"]?.integer ?? 0
                        let leftAt = $0.value.objectValue?["at"]?.stringValue ?? "", rightAt = $1.value.objectValue?["at"]?.stringValue ?? ""
                        return (lhs, leftAt, $0.key) < (rhs, rightAt, $1.key)
                    }.suffix(CapabilityLifecycle.inputLimit))
                }
                evidence["operations"] = .object(operations)
            } else { witnessed = RepairDebt.AbilityRun(id: id, version: version) }
            versions[selected] = .object(evidence)
            let owedVersions = Set(try pendingSurpriseWindow()?.folds.filter { $0.part == id }.map(\.version) ?? [])
            versions = versions.filter { $0.key == currentKey || $0.key == previousKey || owedVersions.contains($0.key) }
            runs["versions"] = .object(versions)
            var upgrade: String?
            if input != nil {
                let back = fields["hand_back"]?.objectValue ?? [:]
                let place = back["step"]?.stringValue ?? (fields["stopped"]?.objectValue?["line"]?.integer).map { "line \($0)" } ?? ""
                let stops = Array(((runs["stops"]?.arrayValue ?? []) + [.string((fields["reason"]?.stringValue ?? outcome) + "@" + place)]).suffix(3))
                runs["stops"] = .array(stops)
                if let repeated = CapabilityLifecycle.repeatedStop(stops.compactMap(\.stringValue)), runs["noted"] != .string(repeated) {
                    runs["noted"] = .string(repeated); upgrade = repeated
                }
            }
            row["runs"] = .object(runs)
            row["useCount"] = .int(try Self.increment(row["useCount"], field: "state.\(id).useCount"))
            if file == current, file.kind == .sense, outcome == "ok", fields["read"] == .bool(true) {
                row["uses"] = .int(try Self.increment(row["uses"], field: "state.\(id).uses"))
            }
            let lastRunAt = try Self.runTime(row["lastRun"]?.objectValue?["at"], field: "state.\(id).lastRun.at")
            if lastRunAt == nil || lastRunAt.map({ $0 <= now }) == true {
                row["lastUsedAt"] = file.kind == .sense ? .double(now.timeIntervalSinceReferenceDate) : .string(at)
                row["lastRunVersion"] = .string(version)
                row["lastRun"] = .object(fields.filter { ["status", "effects", "version", "calls", "error", "stopped", "refreshed",
                    "reason", "reasons", "gate_reason", "not_run_status", "detail", "message", "checker", "remedy", "dispatch_receipt_id"].contains($0.key) }
                    .merging(["outcome": .string(outcome), "at": .string(at)]) { _, new in new })
            }
            if outcome == "ok" { row["lastCleanVersion"] = .string(version) }
            state[id] = .object(row); try writeState(state, changedIDs: [id])
            turn?[RepairDebt.RunCapture.self]?.record(witnessed, act: turn?.act, stamp: receipt.objectValue?["ability_run"])
            if file.kind != .turn { turn?.abilityRounds?.ran(id: id, version: selected) }
            if input != nil {
                let operation = "part." + id
                let run = "part-run:" + UUID().uuidString.lowercased()
                let remedy = fields["stopped"]?.objectValue?["remedy"] ?? fields["remedy"]
                if outcome == "error", !["repair", "person_decides", "correct_arguments", "inspect"].contains(remedy?.objectValue?["kind"]?.stringValue ?? "") {
                    let source = try path(id: id, slot: file == current ? .current : .previous, pathExtension: file.pathExtension).path
                    let fault = fields["error"]?.objectValue ?? fields["stopped"]?.objectValue ?? fields
                    let detail = fault["message"]?.stringValue ?? fault["detail"]?.stringValue ?? fault["reason"]?.stringValue ?? "Ability execution failed."
                    RepairOwed.owe(dataRoot, id: run, kind: .run,
                        cause: turn?.act.map { [$0] } ?? [], operation: operation,
                        owner: source + " > " + version,
                        words: TurnSecretRedactor.redactText(detail) + (file.kind == .turn
                            ? " Tell the user: NativeAgent's turn part failed; preserve its versions and reconcile prior effects."
                            : " Revise code/source in next_call through " + (file.kind == .sense ? "sense.make" : "ability.save")
                                + ", keep that version and reconcile prior effects. Do only what remains. Never repeat effects for proof."),
                        lever: file.kind == .sense ? "sense.make" : file.kind == .part ? "ability.enable" : nil,
                        nextCall: try repairCall(file), tap: file.kind == .turn ? """
                            Report NativeAgent's turn-part execution defect at \(source), version \(version), to the user; preserve every retained version \
                            and prior effect.
                            """ : nil, run: witnessed)
                } else if outcome == "ok" {
                    RepairOwed.settle(dataRoot, operation: operation,
                        evidence: .init(source: "abilities/state.json", id: id + ":" + selected + ":" + String(count)), run: witnessed)
                }
            }
            return (true, upgrade, file.kind == .part)
        }
    }
    private static func runTime(_ value: JSONValue?, field: String) throws -> Date? {
        guard let value else { return nil }
        guard let at = value.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else { throw failure("Invalid run time at \(field).") }
        return at
    }
    static let runOutcomes = ["ok", "cut", "network", "error", "refused"]

    package static func retainedRunOutcome(_ run: [String: JSONValue]) -> String? {
        guard let outcome = run["outcome"]?.stringValue, runOutcomes.contains(outcome) else { return nil }
        return outcome
    }
    public static func runOutcome(_ receipt: JSONValue) -> String {
        let fields = receipt.objectValue ?? [:]
        if fields["status"] == .string("ok") { return "ok" }
        if fields["status"] == .string("refused"), fields["returned"]?.objectValue?["status"] == .string("refused") { return "refused" }
        if fields["status"] == .string("timed_out") { return "cut" }
        let fault = fields["error"]?.objectValue ?? fields["stopped"]?.objectValue ?? fields
        if fault["origin"] == .string("javascript") { return "error" }
        let reason = fault["reason"]?.stringValue ?? fields["reason"]?.stringValue ?? ""
        if ["timeout", "resource_limit", "cancelled"].contains(reason) { return "cut" }
        if ["network", "http", "connection_failed", "connection_closed", "transport", "network_error", "http_error", "transport_error"].contains(
            reason) { return "network" }
        if ["javascript", "script_syntax", "script_name", "bad_output", "output_limit", "unreadable_return",
            "expect_failed", "expected_failure_not_seen", "expected_failure_succeeded", "validation_failed",
            "expect_fail_async", "expect_fail_nested", "expect_fail_one_call", "diverged", "script_error",
            "not_declared", "denied_in_skill", "unknown_action", "unknown_arg", "invalid_args", "missing_arg",
            "not_own_version"].contains(reason) { return "error" }
        let calls = fields["calls"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let failedCall = fault["n"]?.integer.flatMap { n in n > 0 && n <= Int64(calls.count) ? calls[Int(n) - 1] : nil }
            ?? (fields["error"] == nil ? calls.last : nil)
        if let call = failedCall, ![JSONValue.string("ok"), .string("preview"), .string("answered")].contains(call["status"] ?? .null) {
            return runOutcome(.object(call.merging(["calls": .array([])]) { _, new in new }))
        }
        if fields["status"] == .string("error") && reason.isEmpty { return "error" }
        return "refused"
    }
    public func states() throws -> [String: JSONValue] {
        try readState()
    }
    public func saveState(id: String, fields: [String: JSONValue]) throws {
        try updateState(id: id) { $0 = fields }
    }
    public func updateState(id: String, _ change: (inout [String: JSONValue]) -> Void) throws {
        try Self.withLock {
            var stats = try readState(), fields = stats[id]?.objectValue ?? [:]
            let before = stats[id]
            change(&fields); stats[id] = .object(fields)
            if stats[id] != before { try writeState(stats, changedIDs: [id]) }
        }
    }
}
