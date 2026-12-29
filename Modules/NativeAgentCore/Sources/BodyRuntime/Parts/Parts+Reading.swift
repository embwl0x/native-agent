import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import CryptoKit
// Blueprint: | `Parts+Reading.swift` | Resolve part call identities and exact retained reads from the checked inventory |

extension Parts {
    public static func referenceID(_ given: String) -> String {
        ToolNameAliases.authoredTool(given) ?? given.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func row(_ named: String, kind: AbilityStore.Kind? = .part) throws -> [String: JSONValue]? {
        try row(named, in: rows(kind: kind))
    }

    func callIdentity(_ named: String, checkingCatalog: Bool = false) throws -> (id: String, fingerprint: String?)? {
        let rows = try abilities.partCallRows(named: checkingCatalog ? nil : Self.referenceID(named))
        guard let row = row(named, in: rows), let id = Self.string(row, "id") else { return nil }
        return (id, Self.string(row, "codeFingerprint"))
    }

    private func row(_ named: String, in all: [[String: JSONValue]]) -> [String: JSONValue]? {
        Self.match(Self.referenceID(named), in: all) { $0 }
    }

    public static func id(_ given: String) -> String {
        AbilityStore.normalizedID(referenceID(given))
    }

    public func latest(_ row: [String: JSONValue]) throws -> OwnedProgramStore.Candidate? {
        guard let id = Self.string(row, "id"),
              let digest = Self.string(row, "candidateDigest") ?? Self.string(row, "codeFingerprint") else { return nil }
        return try store.load(id: id, digest: digest)
    }

    public func unknown(_ named: String, kind: AbilityStore.Kind? = .part) throws -> Outcome {
        let requested = Array(Self.referenceID(named).lowercased())
        let ids = Set(try rows(kind: kind).compactMap { Self.string($0, "id") })
        let distances: [(id: String, distance: Int)] = ids.map { (id: $0, distance: characterEditDistance(Array($0.lowercased()), requested)) }
        let ordered = distances.sorted { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.id < rhs.id
        }
        let nearest: [String] = ordered.prefix(3).map { $0.id }
        let detail = "No ability of yours is called \(named.isEmpty ? "(none passed)" : named). "
            + (nearest.isEmpty ? "No ability ids are available." : "Nearest ids: \(nearest.joined(separator: ", ")).")
            + " ability.list shows them."
        return (false, detail,
         ["reason": .string("unknown_part"), "effects": .string("none"), "detail": .string(detail),
          "nearest_ids": .array(nearest.map(JSONValue.string)),
          "remedy": .object(["kind": .string("correct_arguments"),
              "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("ability.list")])]),
              "instruction": .string("Choose an exact id from ability.list, or save a new ability.")])])
    }

    static func readCall(_ id: String) -> JSONValue {
        .object(["tool": .string("app"), "input": .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])])
    }

    static func missing(_ named: String) -> ToolFailureError {
        ToolFailureError(PartError.notFound(named).localizedDescription, effects: .none, owner: "abilities",
            nextCall: ToolFailureError.call("app", ["action": .string("ability.list")]), code: "unknown_part", status: .refused,
            instruction: "Choose an exact id from ability.list, or save a new ability.", recovery: .inspect)
    }

    public func read(_ named: String, offset: Int = 0, step: Int? = nil, function: String? = nil, body: String? = nil,
                     reach: Reach = .mind) async throws -> JSONValue {
        if let body, body != "own" && body != "shipped" {
            return .object(["status": .string("invalid_args"), "detail": .string("Choose own or shipped for body.")])
        }
        if function == nil, let body, body != "own" || Self.referenceID(named).lowercased() == Self.turnID {
            return .object(["status": .string("invalid_args"), "detail": .string("Name a function to select its body, or omit body for the whole source.")])
        }
        if let function, function.trimmedNonEmpty == nil || offset != 0 || step != nil {
            return .object(["status": .string("invalid_args"), "detail": .string("Use a function name without offset or step.")])
        }
        let selection = try abilities.withCatalog { snapshot
            -> (row: [String: JSONValue], id: String, turn: AbilityStore.TurnProgramSelection?,
                file: AbilityStore.File?, candidate: OwnedProgramStore.Candidate?)? in
            guard var row = try abilities.reading(Self.referenceID(named), in: snapshot), let id = Self.string(row, "id") else { return nil }
            guard row["status"] != .string("unavailable") else { return (row, id, nil, nil, nil) }
            if row["kind"] == .string("turn") {
                let selected = try abilities.turnProgram(id, in: snapshot)
                row["observations"] = try AbilityStore.withLock {
                    let state = try abilities.states()[id]
                    guard state == snapshot.catalog.states[id] else {
                        throw PartError.invalid("The turn trial changed during this read.")
                    }
                    return try observations(state, function: function)
                }
                return (row, id, selected, selected.file, nil)
            }
            guard row["kind"] == .string("ability"),
                  let digest = Self.string(row, "candidateDigest") ?? Self.string(row, "codeFingerprint") else {
                return (row, id, nil, snapshot.catalog.files.first { $0.id == id }, nil)
            }
            guard let (_, file, candidate) = try store.retainedPart(id: id, digest: digest, in: snapshot) else {
                throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
            }
            if function != nil { return (row, id, nil, file, candidate) }
            let catalog = snapshot.catalog
            let versions = catalog.states[id]?.objectValue?["runs"]?.objectValue?["versions"]?.objectValue ?? [:]
            let current = catalog.retained[.current]?[id], previous = catalog.retained[.previous]?[id]
            let live = current.map { PartTrial.Tally(record: versions[abilities.versionKey($0)], file: $0) }
            let prior: AbilityStore.File? = previous.flatMap { previous in
                current.map(abilities.versionKey) == abilities.versionKey(previous) ? nil : previous
            }
            let baseline = PartTrial.Tally(record: prior.flatMap { versions[abilities.versionKey($0)] }, file: prior)
            if let live { row["learned"] = PartTrial.reading(row["learned"], trial: live, kept: baseline) }
            if let trial = try AbilityStore.openTrial(id: id, row: catalog.states[id]) {
                let tried = current.flatMap(abilities.identity) == trial.version ? live : nil
                let kept = prior.map(abilities.versionKey) == trial.kept ? baseline : PartTrial.Tally(record: versions[trial.kept])
                row["open_trial"] = try openTrial(id, trial, tried: tried ?? .init(record: nil), kept: kept)
            }
            return (row, id, nil, file, candidate)
        }
        guard let (row, id, turn, file, latest) = selection else {
            return .object(try unknown(named, kind: nil).fields.merging(["status": .string("not_found")]) { $1 })
        }
        var read = row.filter { ["id", "kind", "version", "name", "description", "status", "unavailableReason", "triggers", "origin", "overrides",
            "disabledBy", "disabledReason",
                                 "validation_evidence", "candidate_validation_evidence", "learned", "run_counts"].contains($0.key) }
        for name in ["unavailableReason", "disabledBy", "disabledReason"] { read[AnswerName(name).stringValue] = read.removeValue(forKey: name) }
        if row["status"] == .string("unavailable") { return .object(read) }
        if row["kind"] == .string("turn"), file == nil { throw PartError.invalid("The selected turn program is missing.") }
        if let function, let source = latest?.program.source ?? file?.body, latest != nil || file?.pathExtension == "js" {
            guard let version = latest?.digest ?? file?.bodyDigest else { throw PartError.invalid("The function has no source version.") }
            return try await functionReading(id: id, kind: row["kind"]?.stringValue ?? "ability", source: source,
                version: version, name: function, body: body, observations: row["observations"])
        }
        read["status"] = .string("ok"); read["ability_status"] = row["status"] ?? .null
        if row["kind"] == .string("ability") || row["kind"] == .string("sense") {
            do {
                let wakes = try await Self.scheduledWakes(id, dataRoot: root)
                if !wakes.isEmpty { read["next_wakes"] = Self.nextWakes(wakes) }
            } catch { read["next_wakes_error"] = .string(error.localizedDescription) }
            do {
                let usage = try await AbilityStore.wakeUsage(dataRoot: root, part: id)[id] ?? .init()
                read["unasked_wakes"] = usage.counts
                read["last_run_origin"] = .string(usage.lastRunOrigin ?? "unknown")
            } catch {
                read["unasked_wakes_error"] = .string(error.localizedDescription)
            }
        }
        read["open_trial"] = row["open_trial"]
        var declares: [String: JSONValue] = [:]
        if let file, let latest {
            declares = Self.declared(file, latest)
        } else {
            for (key, field) in [("params", "params"), ("input_schema", "inputSchema"), ("actions", "actions"), ("reach", "reach"),
                                 ("wake", "wake"), ("face", "face"), ("resident", "resident")] { declares[key] = row[field] ?? .null }
        }
        if row["kind"] == .string("sense") {
            declares.removeValue(forKey: "resident"); declares["mode"] = row["mode"]
            declares["wake"] = try abilities.read(id: id)?.metadata["wake"] ?? .array([])
        }
        read["declares"] = .object(declares)
        var versions: [String: JSONValue] = [:]
        for (key, field) in [("current", "codeFingerprint"), ("waiting", "candidateDigest"), ("previous", "previousVersion"),
                             ("last_clean", "lastCleanVersion")] { versions[key] = row[field] ?? .null }
        if row["candidateDigest"] != nil { versions["waiting_validation"] = row["candidateValidation"] ?? .null }
        if row["kind"] != .string("ability") {
            versions = ["current": (turn?.file).map { JSONValue.string($0.bodyDigest) } ?? row["version"] ?? .null, "previous": row["previousVersion"] ?? .null]
        }
        read["versions"] = .object(versions)
        if Self.runs(row), let run = Self.runCall(id, row) { read["run"] = run }
        read["converted_versions"] = .array(try (row["kind"] == .string("ability") ? store.conversions(id: id) : []).map { candidate in
            .object(["version": .string(candidate.digest), "converts": Self.fields(candidate.manifest)["converts"] ?? .array([])])
        })
        read["why"] = latest?.manifest.objectValue?["why"]
        if let source = latest?.program.source ?? file?.body {
            if latest != nil || file?.pathExtension == "js" {
                if let digest = latest?.digest ?? turn?.file?.bodyDigest {
                    read["source"] = Self.versionPage(id, source: source, version: digest, offset: offset, reach: reach)
                } else {
                    let version = try (file?.record["version"] ?? .null).serialize(pretty: false)
                    read["source"] = AbilityStore.sourcePage(source, version: version, offset: offset, reach: reach) {
                        .object(["tool": .string("app"), "input": .object(["action": .string("ability.read"),
                            "args": .object(["id": .string(id), "offset": .int(Int64($0))])])])
                    }
                }
                if let turn {
                    read["observations"] = row["observations"]
                    read["trial"] = turn.trial ?? .null
                    if let error = turn.trialError { read["trial_error"] = .string(error) }
                    read.merge(try await turnReading(source: source, step: step)) { _, detail in detail }
                } else if let step {
                    let facts = try await OwnedProgramRunner(dataRoot: root).analyze(source)
                    read["step"] = Self.step(source, step, steps: facts.steps)
                }
            } else { read["guidance"] = .string(source) }
        }
        return .object(read)
    }

    private func openTrial(_ id: String, _ trial: AbilityStore.OpenTrial, tried: PartTrial.Tally, kept: PartTrial.Tally) throws -> JSONValue {
        var reading: [String: JSONValue] = ["version": .string(trial.version), "kept": .string(trial.kept), "opened": .string(trial.opened)]
        if try abilities.goesBack(id: id, trial: trial) {
            reading["go_back"] = .object(["action": .string("ability.save"), "args": .object(["id": .string(id), "set_aside": .bool(true)])])
        }
        reading["missing"] = PartTrial.missing(trial: tried, kept: kept).map(JSONValue.string)
        return .object(reading)
    }

    func readVersion(_ named: String, version: String, offset: Int, turn: Turn?) throws -> JSONValue {
        let id = Self.referenceID(named).lowercased()
        if id == Self.turnID {
            for slot in [AbilityStore.Slot.current, .previous] {
                guard let file = try abilities.read(id: id, slot: slot), file.kind == .turn, file.bodyDigest == version else { continue }
                return .object(["status": .string("ok"), "id": .string(id), "kind": .string(file.kind.rawValue), "name": .string(id),
                    "source": Self.versionPage(id, source: file.body, version: version, offset: offset, reach: turn?.reach ?? .mind)])
            }
        }
        let selected = try abilities.withCatalog { snapshot -> (candidate: OwnedProgramStore.Candidate, read: [String: JSONValue])? in
            guard AbilityStore.isAbilityID(id), let (slot, file, candidate) = try store.retainedPart(id: id, digest: version, in: snapshot) else {
                return nil
            }
            let manifest = Self.fields(candidate.manifest)
            let declares = Self.declared(file, candidate)
            var read: [String: JSONValue] = ["status": .string("ok"), "id": .string(file.id), "kind": .string(file.kind.rawValue),
                "name": manifest["name"] ?? .string(file.id), "declares": .object(declares)]
            read["description"] = manifest["description"]
            read["why"] = manifest["why"]
            let key = abilities.versionKey(file)
            let runs = snapshot.catalog.states[id]?.objectValue?["runs"]?.objectValue
            let evidence = runs?["versions"]?.objectValue?[key]?.objectValue
            var ran: [String: JSONValue] = [:]
            if case .int(let count)? = evidence?["ok"], count > 0 { ran["confirmed"] = .int(count) }
            ran["first_face_return"] = runs?["drawn"]?.objectValue?[version]
            if !ran.isEmpty { read["ran"] = .object(ran) }
            if slot == .current, file.record["status"] == .string("active"), file.record["codeFingerprint"] == .string(candidate.digest),
               let verbs = declares["answers"]?.objectValue, !verbs.isEmpty {
                do {
                    read["verb_links"] = try AppActions.answeredVerbLinks(Set(verbs.keys), part: file.id, snapshot: snapshot, dataRoot: root, turn: turn)
                } catch {
                    read["verb_links_error"] = .string(error.localizedDescription)
                }
            }
            return (candidate, read)
        }
        guard let (candidate, fields) = selected else {
            return .object(["status": .string("unavailable"), "reason": .string("ability_version_unavailable"), "id": .string(id),
                "requested_version": .string(version), "effects": .string("none"),
                "detail": .string("Ability \(id) has no retained version \(version). ability.read {id:\"\(id)\"} names the versions it retains.")])
        }
        var read = fields
        read["source"] = Self.versionPage(candidate.id, source: candidate.program.source, version: candidate.digest, offset: offset, reach: turn?.reach ?? .mind)
        return .object(read)
    }

    static func declared(_ file: AbilityStore.File, _ candidate: OwnedProgramStore.Candidate) -> [String: JSONValue] {
        var declares = file.part.filter { ["reach", "wake", "face", "resident", "answers"].contains($0.key) }
        declares["params"] = fields(candidate.manifest)["params"] ?? .null
        declares["input_schema"] = candidate.program.schema
        declares["actions"] = .array(candidate.program.dependencies.map(JSONValue.string))
        return declares
    }

    static func versionPage(_ id: String, source: String, version: String, offset: Int, reach: Reach) -> JSONValue {
        AbilityStore.sourcePage(source, version: version, offset: offset, reach: reach) {
            .object(["tool": .string("app"), "input": .object(["action": .string("ability.read-version"), "args": .object([
                "id": .string(id), "version": .string(version), "offset": .int(Int64($0)),
            ])])])
        }
    }

    static func step(_ source: String, _ n: Int, steps: [OwnedProgram.Analysis.Step]) -> JSONValue {
        let lines = OwnedProgram.Analysis.lines(source)
        let starts = steps.map { $0.line - 1 }
        guard n >= 1, n <= starts.count else {
            let instruction = starts.isEmpty ? "This code declares no app.step calls; omit step to read its source."
                : "Set step to an integer from 1 to \(starts.count), or omit it to read the source."
            return .object(["status": .string("refused"), "reason": .string("invalid_ability_step"), "effects": .string("none"),
                "argument_path": .string("step"), "accepted": .string(starts.isEmpty ? "omit step; no steps exist" : "an integer from 1 to \(starts.count)"),
                "detail": .string("The code declares \(starts.count) app.step calls; step \(n) does not select one."),
                "remedy": .object(["kind": .string("correct_arguments"), "instruction": .string(instruction), "next_call": .null])])
        }
        let at = n - 1
        var out: [String: JSONValue] = ["step": .string("\(n) of \(starts.count)")]
        if let label = steps[at].label { out["label"] = .string(label) }
        if let guidance = steps[at].guidance { out["guidance"] = .string(guidance) }
        let end = at + 1 < starts.count ? max(starts[at] + 1, starts[at + 1]) : lines.count
        out["lines"] = .string("\(starts[at] + 1)-\(end)")
        out["source"] = .string(lines[starts[at]..<end].joined(separator: "\n"))
        return .object(out)
    }

    static func verb(_ id: String, _ part: [String: JSONValue]) -> String? {
        guard part["answers"]?.objectValue?.isEmpty != false else { return nil }
        return part["face"]?.objectValue?["action"]?.stringValue ?? ToolNameAliases.authoredAction(id)
    }

    static func runCall(_ id: String, _ part: [String: JSONValue], input: JSONValue = .object([:])) -> JSONValue? {
        guard let verb = verb(id, part), input.schemaProblem(schema: part["inputSchema"] ?? .object([:])) == nil else { return nil }
        return .object(["action": .string(verb), "args": input])
    }

    static func firstCall(_ id: String, _ part: [String: JSONValue]) -> JSONValue? {
        runCall(id, part) ?? verb(id, part).map { verb in
            let required = Set(JSONValue.stringArray(part["inputSchema"]?.objectValue?["required"]))
            return .object(["action": .string(verb), "args": .object(Dictionary(uniqueKeysWithValues: required.map { ($0, JSONValue.null) }))])
        }
    }

    static func runWords(_ id: String, _ part: [String: JSONValue]) -> String {
        guard let verb = verb(id, part) else {
            let stands = Hand.entries(in: part["answers"]), own = (part["answers"]?.objectValue ?? [:]).keys.filter { !stands.contains($0) }.sorted()
            return [stands.isEmpty ? nil : "it stands before \(stands.joined(separator: ", ")) as my hand, so call that as always",
                    own.isEmpty ? nil : "call its declared verbs \(own.joined(separator: ", ")) with the args each declares"].compactMap { $0 }.joined(separator: "; ")
        }
        return "run it as \(verb) with the input its params declare"
    }

    static func offerWords(_ id: String, _ part: [String: JSONValue]) -> String {
        guard let verb = verb(id, part) else { return runWords(id, part) + "." }
        let needs = JSONValue.stringArray(part["inputSchema"]?.objectValue?["required"])
        let shown = (try? JSONValue.object(["action": .string(verb), "args": .object([:])]).serialize(pretty: false)) ?? verb
        return "call \(shown)" + (needs.isEmpty ? "." : ", adding \(needs.joined(separator: ", ")) from this request.")
    }

    public func list(offset: Int = 0, limit: Int? = nil, reach: Reach = .mind, versioned: Bool = false) throws -> JSONValue {
        let (rows, page, version) = try abilities.listing(offset: offset, limit: reach.rows(limit, usual: 40, most: 40), versioned: versioned)
        let start = page.lowerBound
        let room = reach.isCode ? reach.room : 24_000
        var bytes = 0
        let parts = try Reach.code(room: room).told(rows[page], spent: &bytes) { row in
            let id = Self.string(row, "id") ?? ""
            let run = Self.runs(row) ? Self.runCall(id, row)?.objectValue?["action"]?.stringValue : nil
            let last: String? = if case .double(let stamp)? = row["lastUsedAt"] {
                NativeTimestampFormat.plainZulu(Date(timeIntervalSinceReferenceDate: stamp))
            } else { row["lastUsedAt"]?.stringValue }
            return AbilityEntry(row, lastRunAt: last, nextCall: run.map { ActionCall(action: $0, args: [:]) })
        }
        let end = start + parts.count, more = end < rows.count
        var next: [String: JSONValue] = ["offset": .int(Int64(end))]
        next["limit"] = limit.map { .int(Int64($0)) }
        var list = AbilityList(abilities: parts, count: parts.count, total: rows.count, offset: start, hasMore: more, nextOffset: more ? end : nil,
            nextCall: more ? .init(action: "ability.list", args: next) : nil)
        if start == 0 {
            let byKind = try Dictionary(grouping: rows) { try JSONRow(.object($0)).string("kind") }
            list.kindTotals = byKind.mapValues(\.count)
            list.stateTotalsScope = "Abilities only. Pending versions and failed validations can overlap other states."
            let abilities = byKind[AbilityStore.Kind.part.rawValue] ?? []
            let pending = abilities.compactMap { row in
                row["candidateDigest"]?.stringValue == nil ? nil : row["id"]?.stringValue
            }
            list.stateTotals = Self.stateTotals(abilities, pending: pending.count)
            list.pendingIds = pending.sorted()
            do { list.notRunForAMonth = try unused(at: Date()) }
            catch { list.notRunForAMonthError = error.localizedDescription }
        }
        return try list.answer(status: "ok", version.map { ["version": .string($0)] } ?? [:])
    }

    static func stateTotals(_ abilities: [[String: JSONValue]], pending: Int) -> [String: Int] {
        ["active": abilities.count { $0["status"] == .string("active") }, "pending": pending,
         "disabled": abilities.count { $0["status"] == .string("disabled") },
         "failed": abilities.count { $0["status"] == .string("failed") || $0["validationErrors"]?.arrayValue?.isEmpty == false }]
    }
}
