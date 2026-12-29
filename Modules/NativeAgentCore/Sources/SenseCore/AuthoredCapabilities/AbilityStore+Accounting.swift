import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AbilityStore+Accounting.swift` | Ability accounting, durable run evidence and learned input projection |

extension AbilityStore {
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

    @concurrent package func settleRun(id: String, version: String, receipt: JSONValue, input: OwnedProgramRunner.Input?, dependencySnapshot: JSONValue? = nil,
        turn: Turn?, at: Date = Date(), history: Data? = nil) async -> JSONValue {
        return await settle {
            var fields = receipt.objectValue ?? [:]
            fields["ability_run"] = .object(["id": .string(id), "version": .string(version),
                "at": .string(NativeTimestampFormat.fractionalZulu(at))])
            do {
                let recorded = try accounting {
                    try recordRunEvidence(id: id, version: version, raw: &fields, input: input, nativeSense: nil,
                                          dependencySnapshot: dependencySnapshot, turn: turn)
                }
                if !recorded.written { fields.removeValue(forKey: "refreshed") }
                if let upgrade = recorded.upgrade { fields["upgrade"] = .string(upgrade) }
                if recorded.part {
                    do { try await retainPartRun(id, turn: turn, fields: fields, at: at, history: history) }
                    catch {
                        nativeLog("[ability] Recorded run detail unavailable for %@: %@", id, TurnSecretRedactor.redactText(error.localizedDescription))
                    }
                }
            } catch {
                fields.removeValue(forKey: "refreshed")
                fields["accounting_error"] = .string(error.localizedDescription)
            }
            fields.removeValue(forKey: "dependencySnapshot")
            return .object(fields)
        }
    }

    @discardableResult
    public func recordRun(id: String, version: String, receipt: JSONValue, input: JSONValue? = nil, nativeSense: JSONValue? = nil,
        turn: Turn?) throws -> Int? {
        var fields = receipt.objectValue ?? [:]
        return try accounting {
            try recordRunEvidence(id: id, version: version, raw: &fields, input: input.map { OwnedProgramRunner.Input($0) }, nativeSense: nativeSense, dependencySnapshot: nil, turn: turn).readCount
        }
    }
    package func firstFace(id: String, version: String, at: Date) throws {
        try accounting {
            try Self.withLock {
                var row = try readState()[id]?.objectValue ?? [:]
                var runs = row["runs"]?.objectValue ?? [:]
                var drawn = try Self.accountingObject(runs["drawn"], field: "state.\(id).runs.drawn")
                guard drawn[version] == nil else { return }
                let retained = try readFiles(id: id) { file in
                    try [file(.current), file(.previous)].compactMap { $0.flatMap(identity) }
                }
                guard retained.contains(version) else { return }
                drawn[version] = .string(NativeTimestampFormat.fractionalZulu(at))
                runs["drawn"] = .object(drawn.filter { retained.contains($0.key) })
                row["runs"] = .object(runs)
                try writeRow(id, row)
            }
        }
    }

    public func recordRounds(id: String, version: String, rounds: AbilityRounds.Count, turn: Turn?) throws {
        try accounting {
            try Self.withLock {
                guard let current = try readFile(id: id, slot: .current) else { return }
                var row = try readState()[id]?.objectValue ?? [:], runs = row["runs"]?.objectValue ?? [:]
                var versions = runs["versions"]?.objectValue ?? [:]
                guard try [current, readFile(id: id, slot: .previous)].compactMap({ $0 }).contains(where: { versionKey($0) == version }),
                      case .object(var evidence)? = versions[version] else { return }
                let path = "state.\(id).runs.versions.\(version)"
                func adding(_ count: Int, to value: JSONValue?, at field: String) throws -> JSONValue {
                    var histogram = try Self.accountingObject(value, field: field)
                    let bucket = String(count)
                    histogram[bucket] = .int(try Self.increment(histogram[bucket], field: field + "." + bucket))
                    return .object(histogram)
                }
                evidence["rounds"] = try adding(rounds.total, to: evidence["rounds"], at: path + ".rounds")
                let retained = Set((evidence["operations"]?.objectValue ?? [:]).values.compactMap {
                    $0.objectValue?["scope"]?.objectValue?["input_digest"]?.stringValue
                })
                var measured = try Self.accountingObject(evidence["input_rounds"], field: path + ".input_rounds")
                for (input, count) in rounds.inputs where retained.contains(input) {
                    measured[input] = try adding(count, to: measured[input], at: path + ".input_rounds." + input)
                }
                evidence["input_rounds"] = measured.isEmpty ? nil : .object(measured)
                versions[version] = .object(evidence)
                runs["versions"] = .object(versions); row["runs"] = .object(runs)
                try writeRow(id, row)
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
    package var surpriseWindowURL: URL { root.appendingPathComponent(".night-fold.json") }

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
        try accounting {
            try Self.withLock {
                var row = try readState()[id]?.objectValue ?? [:], runs = row["runs"]?.objectValue ?? [:]
                var versions = runs["versions"]?.objectValue ?? [:]
                var evidence = try Self.accountingObject(versions[version], field: "state.\(id).runs.versions.\(version)")
                guard !evidence.isEmpty else { throw Self.failure("The prepared surprise fold's run evidence is unavailable for \(id)@\(version).") }
                if let saved = evidence["surprise_through"] {
                    guard let end = saved.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else {
                        throw Self.failure("Invalid surprise watermark for \(id)@\(version).")
                    }
                    if through <= end { return }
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
                runs["versions"] = .object(versions); row["runs"] = .object(runs)
                try writeRow(id, row)
            }
        }
    }
    public static let hoursKept: TimeInterval = 28 * 86_400
    public func versionKey(_ file: File) -> String {
        (identity(file) ?? file.bodyDigest) + "@" + String(file.metadata["version"]?.integer ?? 1)
    }
    package func goesBack(id: String, trial: OpenTrial) throws -> Bool {
        try readFiles(id: id) { file in
            if let current = try file(.current), identity(current) == trial.version {
                return try file(.previous).map(versionKey) == trial.kept
            }
            return try file(.next).flatMap(identity) == trial.version
        }
    }
    public static let trialVerdicts = Set(TrialVerdict.allCases.map(\.rawValue))
    public static let trialDeciders: Set<String> = ["agent", "person", "stem"]
    public enum TrialChange: Sendable {
        case open(version: String, kept: String, why: String, keptTurns: JSONValue? = nil,
                  measure: String? = nil, functions: JSONValue? = nil, predecessor: JSONValue? = nil)
        case settingAside(version: String, why: String?)
        case reconcile(by: String)
        case judged(verdict: String, why: String? = nil)
        case baseline(version: String, kept: JSONValue)
        case told(version: String, grounds: String?)
    }
    @discardableResult
    public func changeTrial(id: String, _ change: TrialChange, turn: Turn?) throws -> JSONValue? {
        switch change {
        case .reconcile(let by):
            guard Self.trialDeciders.contains(by) else { throw Self.failure("A trial is decided by \(Self.trialDeciders.sorted().joined(separator: ", ")).") }
        case .judged(let verdict, let why):
            guard Self.trialVerdicts.contains(verdict) else { throw Self.failure("A trial closes as \(Self.trialVerdicts.sorted().joined(separator: ", ")).") }
            guard why == nil || verdict == "set_aside" else { throw Self.failure("A judged why belongs to a set aside, not \(verdict).") }
        case .open, .settingAside, .baseline, .told: break
        }
        return try accounting {
            try Self.withLock {
                var row = try readState()[id]?.objectValue ?? [:]
                let at = NativeTimestampFormat.plainZulu(Date())
                func write(_ value: JSONValue?) throws -> JSONValue? {
                    try writeRow(id, row)
                    return value
                }
                if case .open(let version, let kept, let why, let keptTurns, let measure, let functions, let predecessor) = change {
                    guard row["trial"] == nil else { return nil }
                    var fields: [String: JSONValue] = ["version": .string(version), "kept": .string(kept), "why": .string(why), "opened": .string(at)]
                    fields["kept_turns"] = keptTurns
                    if id == "turn" {
                        fields["trial_id"] = .string(UUID().uuidString)
                        fields["predecessor"] = predecessor
                        fields["functions"] = functions
                        if let measure {
                            fields["measure"] = .string(measure)
                            fields["start"] = try AttentionNotebook.read(dataRoot: dataRoot)[measure] ?? .null
                        }
                    }
                    let trial = JSONValue.object(fields)
                    row["trial"] = trial
                    return try write(trial)
                }
                guard let open = row["trial"] else { return nil }
                guard case .object(var trial) = open, let version = trial["version"]?.stringValue else {
                    throw Self.failure("Invalid trial at state.\(id).trial.")
                }
                let aside = trial["aside"]?.objectValue
                func close(_ verdict: String, by: String, why: String? = nil) throws -> JSONValue? {
                    let closed: [JSONValue]
                    switch row["trials"] {
                    case nil: closed = []
                    case .array(let list)?: closed = list
                    default: throw Self.failure("Invalid trials at state.\(id).trials.")
                    }
                    if id == "turn", let key = trial["measure"]?.stringValue {
                        trial["end"] = try AttentionNotebook.read(dataRoot: dataRoot)[key] ?? .null
                    }
                    trial.removeValue(forKey: "aside"); trial.removeValue(forKey: "told")
                    trial["closed"] = .string(at); trial["verdict"] = .string(verdict); trial["by"] = .string(by)
                    if verdict == "set_aside", let why = why.map(JSONValue.string) ?? aside?["why"] { trial["set_aside_why"] = why }
                    row.removeValue(forKey: "trial")
                    row["trials"] = .array(Array((closed + [.object(trial)]).suffix(CapabilityLifecycle.inputLimit)))
                    return try write(.object(trial))
                }
                switch change {
                case .open: return nil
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
                    guard let marked, !live.contains(marked) else { return nil }
                    trial.removeValue(forKey: "aside"); row["trial"] = .object(trial)
                    return try write(.object(trial))
                case .judged(let verdict, let why):
                    return try close(verdict, by: "stem", why: why)
                case .baseline(let of, let kept):
                    guard version == of, trial["kept_turns"] == nil else { return nil }
                    trial["kept_turns"] = kept; row["trial"] = .object(trial)
                    return try write(.object(trial))
                case .told(let of, let grounds):
                    guard version == of, trial["told"]?.stringValue != grounds else { return nil }
                    trial["told"] = grounds.map(JSONValue.string); row["trial"] = .object(trial)
                    return try write(.object(trial))
                }
            }
        }
    }
    func accounting<T>(_ write: () throws -> T) throws -> T {
        do { return try write() }
        catch is CancellationError { throw CancellationError() }
        catch { throw error as? ToolFailureError ?? repairFailure(source: runsURL, detail: error.localizedDescription) }
    }
    private static let lastRunKeys: Set<String> = [
        "status", "effects", "version", "calls", "error", "stopped", "refreshed",
        "reason", "reasons", "gate_reason", "not_run_status", "detail", "message",
        "checker", "remedy", "dispatch_receipt_id"
    ]
    private static let accountingReceiptKeys = lastRunKeys.union(["dependencySnapshot", "read", "hand_back"])

    private static func recordOperation(_ input: JSONValue, inputDigest: String, file: File, receipt: JSONValue,
                                        fields: [String: JSONValue], outcome: String, at: String, count: Int64,
                                        field: String, evidence: inout [String: JSONValue]) throws {
        let calls = (fields["calls"]?.arrayValue ?? []).map {
            JSONValue.object(($0.objectValue ?? [:]).filter { ["call", "line", "status", "effects"].contains($0.key) })
        }
        let scope: JSONValue = .object([
            "input_digest": .string(inputDigest),
            "calls": .array(calls),
        ])
        let digest = try scope.serializedSHA256()
        var operations = evidence["operations"]?.objectValue ?? [:], operation = operations[digest]?.objectValue ?? [:]
        if operation["first_seen"] == nil { operation["first_seen"] = operation["at"] ?? .string(at) }
        if let verb = input.objectValue?["verb"]?.stringValue, file.metadata["answers"]?.objectValue?[verb] != nil {
            operation["verb"] = .string(verb)
        }
        operation["scope"] = scope
        operation["input_preview"] = .string(String(try Self.inputDescription(input).serialize(pretty: false).prefix(1024)))
        let result = outcome == "ok" ? "completed" : outcome
        operation[result] = .int(try Self.increment(operation[result], field: field + ".operations.\(digest)." + result))
        operation["at"] = .string(at); operation["last_run"] = .int(count); operation["last"] = .string(result)
        if let needs = Self.returned(receipt)?["needs_me"], needs != .null, needs != .bool(false) {
            operation["asked_judgment"] = .int(try Self.increment(operation["asked_judgment"], field: field + ".operations.\(digest).asked_judgment"))
        }
        operations[digest] = .object(operation)
        if operations.count > CapabilityLifecycle.inputLimit {
            operations = Dictionary(uniqueKeysWithValues: operations.sorted {
                let lhs = $0.value.objectValue?["last_run"]?.integer ?? 0, rhs = $1.value.objectValue?["last_run"]?.integer ?? 0
                let leftAt = $0.value.objectValue?["at"]?.stringValue ?? "", rightAt = $1.value.objectValue?["at"]?.stringValue ?? ""
                return (lhs, leftAt, $0.key) < (rhs, rightAt, $1.key)
            }.suffix(CapabilityLifecycle.inputLimit))
            if let measured = evidence["input_rounds"]?.objectValue {
                let retained = Set(operations.values.compactMap { $0.objectValue?["scope"]?.objectValue?["input_digest"]?.stringValue })
                evidence["input_rounds"] = .object(measured.filter { retained.contains($0.key) })
            }
        }
        evidence["operations"] = .object(operations)
    }

    private func recordRunEvidence(id: String, version: String, raw: inout [String: JSONValue], input: OwnedProgramRunner.Input?, nativeSense: JSONValue?,
                                   dependencySnapshot: JSONValue?, turn: Turn?) throws -> (
        written: Bool,
        upgrade: String?,
        part: Bool, readCount: Int?) {
        return try Self.withLock {
            let files = try readFiles(id: id) { file -> (File, File?)? in
                guard let current = try file(.current) ?? nativeSense.map({
                    try File(id: id, kind: .sense, metadata: ["record": $0, "version": $0.objectValue?["version"] ?? .int(1)], body: "", pathExtension: "js")
                }) else { return nil }
                return (current, try file(.previous))
            }
            guard let (current, previous) = files else { return (false, nil, false, nil) }
            let currentKey = versionKey(current), previousKey = previous.map(versionKey)
            let isCurrent = identity(current) == version
            let file: File, selected: String
            if isCurrent { file = current; selected = currentKey }
            else if let previous, let previousKey, identity(previous) == version { file = previous; selected = previousKey }
            else { return (false, nil, false, nil) }
            var row = try readState()[id]?.objectValue ?? [:]
            var runs = row["runs"]?.objectValue ?? [:], versions = runs["versions"]?.objectValue ?? [:]
            let now: Date
            if let run = raw["ability_run"] {
                guard let fields = run.objectValue, fields["id"] == .string(id), fields["version"] == .string(version),
                      let parsed = fields["at"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else {
                    throw Self.failure("Invalid run time for \(id)@\(version).")
                }
                now = parsed
            } else { now = Date() }
            let at = NativeTimestampFormat.fractionalZulu(now)
            var evidence = versions[selected]?.objectValue ?? [:]
            if let snapshot = dependencySnapshot?.objectValue {
                let before = evidence["dependencySnapshot"]?.objectValue ?? [:]
                let sealed = file.metadata["candidate"]?.objectValue?["dependencyShapes"]?.objectValue ?? [:]
                let refreshed: [JSONValue] = snapshot.keys.sorted().compactMap { action in
                    guard snapshot[action] != .null else { return nil }
                    let prior = before[action].flatMap { $0 == .null ? nil : $0 } ?? sealed[action]
                    guard let args = prior?.objectValue?["args_schema"], args != snapshot[action]?.objectValue?["args_schema"] else { return nil }
                    let added = Self.acceptedNames(snapshot[action]).subtracting(Self.acceptedNames(prior)).sorted().prefix(6)
                    return .string("""
                    refreshed: \(action) schema changed\(added.isEmpty ? "" : ", now also accepts " + added.joined(separator: ", ")); \
                    this ability's statically readable calls still fit; computed arguments are checked at the door
                    """)
                }
                raw["dependencySnapshot"] = .object(snapshot)
                if !refreshed.isEmpty { raw["refreshed"] = .array(refreshed) }
            }
            let receipt = JSONValue.object(raw)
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
            let retainedReceipt = JSONValue.object(raw.filter { Self.accountingReceiptKeys.contains($0.key) })
            let fields = Self.redactedEvidence(retainedReceipt).objectValue ?? [:]
            if let snapshot = fields["dependencySnapshot"] { evidence["dependencySnapshot"] = snapshot }
            var readCount: Int?
            if file.kind == .sense, outcome == "ok", fields["read"] == .bool(true) {
                evidence["reads"] = .int(try Self.increment(evidence["reads"], field: field + ".reads"))
                if isCurrent {
                    let uses = try Self.increment(row["uses"], field: "state.\(id).uses")
                    row["uses"] = .int(uses)
                    readCount = Int(exactly: uses)
                }
            }
            let inputDigest = try input.map { SHA256Hex.of(try $0.bytes.get()) }
            if let input, let inputDigest {
                try Self.recordOperation(input.supplied, inputDigest: inputDigest, file: file, receipt: receipt, fields: fields,
                                         outcome: outcome, at: at, count: count, field: field, evidence: &evidence)
            }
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
            let lastRunAt = try Self.runTime(row["lastRun"]?.objectValue?["at"], field: "state.\(id).lastRun.at")
            var lastRunChanged = false
            let lastUsed: Date?
            if let seconds = row["lastUsedAt"]?.finiteDoubleValue { lastUsed = Date(timeIntervalSinceReferenceDate: seconds) }
            else { lastUsed = row["lastUsedAt"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) }
            if now >= (lastUsed ?? lastRunAt ?? .distantPast) {
                row["lastUsedAt"] = file.kind == .sense ? .double(now.timeIntervalSinceReferenceDate) : .string(at)
            }
            if isCurrent, now >= (lastRunAt ?? .distantPast) {
                let before = (row["lastRunVersion"], row["lastRun"]?.objectValue)
                row["lastRunVersion"] = .string(version)
                var last = fields.filter { Self.lastRunKeys.contains($0.key) }
                last["outcome"] = .string(outcome); last["at"] = .string(at)
                if outcome == "unconfirmed" { last["said_failed"] = Self.saidFailed(receipt).map(JSONValue.string) }
                if Self.fails(last) {
                    let earlier = before.0 == .string(version) ? before.1.flatMap { Self.fails($0) ? $0["failed_since"] ?? $0["at"] : nil } : nil
                    last["failed_since"] = earlier ?? .string(at)
                    if let steering = turn?[RunSteering.self], steering.id == id { last["steered_by"] = .array(steering.steeredBy.map(JSONValue.string)) }
                }
                row["lastRun"] = .object(last)
                lastRunChanged = before.0 != row["lastRunVersion"]
                    || ["outcome", "error", "stopped", "reason", "message", "detail", "said_failed"].contains { before.1?[$0] != row["lastRun"]?.objectValue?[$0] }
            }
            if outcome == "ok" { row["lastCleanVersion"] = .string(version) }
            try writeRow(id, row)
            if lastRunChanged { NotificationCenter.default.post(name: Self.lastRunDidChange, object: nil) }
            if file.kind != .turn { turn?.abilityRounds?.ran(id: id, version: selected, input: inputDigest) }
            return (true, upgrade, file.kind == .part, readCount)
        }
    }
    private static func runTime(_ value: JSONValue?, field: String) throws -> Date? {
        guard let value else { return nil }
        guard let at = value.stringValue.flatMap(NativeTimestampFormat.parseISO8601) else { throw failure("Invalid run time at \(field).") }
        return at
    }
    static let runOutcomes = ["ok", "unconfirmed", "cut", "network", "error", "refused"]

    package static func retainedRunOutcome(_ run: [String: JSONValue]) -> String? {
        guard let outcome = run["outcome"]?.stringValue, runOutcomes.contains(outcome) else { return nil }
        return outcome
    }
    static func returned(_ receipt: JSONValue) -> [String: JSONValue]? {
        receipt.objectValue?["returned"]?.objectValue ?? receipt.objectValue?["result"]?.objectValue?["returned"]?.objectValue
    }
    static func runOutcome(_ receipt: JSONValue) -> String {
        let fields = receipt.objectValue ?? [:]
        if fields["status"] == .string("ok") {
            let said = returned(receipt)
            guard fields["effects"] != .string("unknown"), fields["effects"] != .string("partial"),
                  said?["ok"] != .bool(false), said?["status"] == nil || said?["status"] == .string("ok") || said?["status"] == .string("completed"),
                  ranClean(fields["calls"]?.arrayValue ?? []) else { return "unconfirmed" }
            return "ok"
        }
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
            var fields = try readState()[id]?.objectValue ?? [:]
            change(&fields)
            try writeRow(id, fields)
        }
    }
}
