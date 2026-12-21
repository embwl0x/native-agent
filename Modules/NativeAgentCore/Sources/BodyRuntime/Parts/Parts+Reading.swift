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

    func callIdentity(_ named: String) throws -> (id: String, fingerprint: String?)? {
        guard let row = try row(named, in: abilities.partCallRows()), let id = Self.string(row, "id") else { return nil }
        return (id, Self.string(row, "codeFingerprint"))
    }

    private func row(_ named: String, in all: [[String: JSONValue]]) -> [String: JSONValue]? {
        let name = Self.referenceID(named)
        return all.first { Self.string($0, "id")?.caseInsensitiveCompare(name) == .orderedSame }
            ?? all.first { Self.string($0, "name")?.caseInsensitiveCompare(name) == .orderedSame }
            ?? all.first { Self.string(Self.fields($0["face"] ?? .null), "action")?.caseInsensitiveCompare(name) == .orderedSame }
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

    public func read(_ named: String, offset: Int = 0, step: Int? = nil) async throws -> JSONValue {
        let selection = try abilities.withCatalog { snapshot
            -> (row: [String: JSONValue], id: String, turn: AbilityStore.TurnProgramSelection?,
                part: (file: AbilityStore.File, candidate: OwnedProgramStore.Candidate)?)? in
            guard let row = try self.row(named, in: rows(kind: nil, snapshot: snapshot)), let id = Self.string(row, "id") else { return nil }
            guard row["status"] != .string("unavailable") else { return (row, id, nil, nil) }
            if row["kind"] == .string("turn") { return (row, id, try abilities.turnProgram(id, in: snapshot), nil) }
            guard row["kind"] == .string("ability"),
                  let digest = Self.string(row, "candidateDigest") ?? Self.string(row, "codeFingerprint") else { return (row, id, nil, nil) }
            guard let (_, file, candidate) = try store.retainedPart(id: id, digest: digest, in: snapshot) else {
                throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
            }
            return (row, id, nil, (file, candidate))
        }
        guard let (row, id, turn, part) = selection else {
            return .object(try unknown(named, kind: nil).fields.merging(["status": .string("not_found")]) { $1 })
        }
        var read = row.filter { ["id", "kind", "version", "name", "description", "status", "unavailableReason", "triggers", "origin", "overrides",
            "disabledBy", "disabledReason",
                                 "validation_evidence", "candidate_validation_evidence", "learned", "run_counts"].contains($0.key) }
        if row["status"] == .string("unavailable") { return .object(read) }
        read["status"] = .string("ok"); read["ability_status"] = row["status"] ?? .null
        if row["kind"] == .string("ability") {
            do {
                let usage = try await AbilityStore.wakeUsage(dataRoot: root, part: id)[id] ?? .init()
                read["unasked_wakes"] = usage.counts
                read["last_run_origin"] = .string(usage.lastRunOrigin ?? "unknown")
            } catch {
                read["unasked_wakes_error"] = .string(error.localizedDescription)
            }
        }
        var declares: [String: JSONValue] = [:]
        if let part {
            declares = Self.declared(part.file, part.candidate)
        } else {
            for (key, field) in [("params", "params"), ("input_schema", "inputSchema"), ("actions", "actions"), ("reach", "reach"),
                                 ("wake", "wake"), ("face", "face"), ("resident", "resident")] { declares[key] = row[field] ?? .null }
        }
        if row["kind"] == .string("sense") {
            declares.removeValue(forKey: "wake"); declares.removeValue(forKey: "resident"); declares["mode"] = row["mode"]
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
        let latest = part?.candidate
        let file: AbilityStore.File?
        if row["kind"] == .string("turn") {
            guard let current = turn?.file else { throw PartError.invalid("The selected turn program is missing.") }
            file = current
        } else { file = latest == nil ? try abilities.files().first(where: { $0.id == id }) : nil }
        if let source = latest?.program.source ?? file?.body {
            if latest != nil || file?.pathExtension == "js" {
                if let latest {
                    read["source"] = Self.versionPage(latest.id, source: source, version: latest.digest, offset: offset)
                } else if let current = turn?.file {
                    read["source"] = Self.versionPage(id, source: source, version: current.bodyDigest, offset: offset)
                } else {
                    let version = try (file?.record["version"] ?? .null).serialize(pretty: false)
                    read["source"] = AbilityStore.sourcePage(source, version: version, offset: offset) {
                        .object(["tool": .string("app"), "input": .object(["action": .string("ability.read"),
                            "args": .object(["id": .string(id), "offset": .int(Int64($0))])])])
                    }
                }
                if let turn {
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

    func readVersion(_ named: String, version: String, offset: Int, turn: Turn?) throws -> JSONValue {
        let id = Self.referenceID(named).lowercased()
        if id == Self.turnID {
            for slot in [AbilityStore.Slot.current, .previous] {
                guard let file = try abilities.read(id: id, slot: slot), file.kind == .turn, file.bodyDigest == version else { continue }
                return .object(["status": .string("ok"), "id": .string(id), "kind": .string(file.kind.rawValue), "name": .string(id),
                    "source": Self.versionPage(id, source: file.body, version: version, offset: offset)])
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
        read["source"] = Self.versionPage(candidate.id, source: candidate.program.source, version: candidate.digest, offset: offset)
        return .object(read)
    }

    static func declared(_ file: AbilityStore.File, _ candidate: OwnedProgramStore.Candidate) -> [String: JSONValue] {
        var declares = file.part.filter { ["reach", "wake", "face", "resident", "answers"].contains($0.key) }
        declares["params"] = fields(candidate.manifest)["params"] ?? .null
        declares["input_schema"] = candidate.program.schema
        declares["actions"] = .array(candidate.program.dependencies.map(JSONValue.string))
        return declares
    }

    static func versionPage(_ id: String, source: String, version: String, offset: Int) -> JSONValue {
        AbilityStore.sourcePage(source, version: version, offset: offset) {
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

    static func runCall(_ id: String, _ part: [String: JSONValue]) -> JSONValue? {
        guard part["face"]?.objectValue?["action"] == nil, part["answers"]?.objectValue?.isEmpty != false,
              JSONValue.object([:]).schemaProblem(schema: part["inputSchema"] ?? .object([:])) == nil else { return nil }
        return .object(["action": .string("authored." + id), "args": .object([:])])
    }

    static func runWords(_ id: String, _ part: [String: JSONValue]) -> String {
        if let verbs = part["answers"]?.objectValue, !verbs.isEmpty {
            return "call its declared verbs \(verbs.keys.sorted().joined(separator: ", ")) with the args each declares"
        }
        if let action = part["face"]?.objectValue?["action"]?.stringValue {
            return "run it as \(action) with the input its params declare"
        }
        return "run it as authored.\(id) with the input its params require"
    }

    public func list(offset: Int = 0) throws -> JSONValue {
        let (rows, page) = try abilities.listing(offset: offset, limit: 40)
        let start = page.lowerBound
        var parts: [JSONValue] = []
        var bytes = 0
        for row in rows[page] {
            let id = Self.string(row, "id") ?? ""
            var item = row.filter { ["id", "kind", "version", "name", "description", "status", "unavailableReason"].contains($0.key) }
            item["run_counts"] = row["run_counts"]
            let last = row["lastUsedAt"]
            if case .double(let stamp)? = last {
                item["last_run_at"] = .string(NativeTimestampFormat.plainZulu(Date(timeIntervalSinceReferenceDate: stamp)))
            } else { item["last_run_at"] = last ?? .null }
            if case .object(let rounds)? = row["learned"]?.objectValue?["use"]?.objectValue?["rounds_per_use"], !rounds.isEmpty {
                item["rounds_per_use"] = .object(rounds)
            }
            item["next_call"] = (Self.runs(row) ? Self.runCall(id, row) : nil)
                ?? .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])
            let value = JSONValue.object(item)
            let size = try value.serializedData(pretty: false).count
            if !parts.isEmpty, bytes + size > 24_000 { break }
            parts.append(value); bytes += size
        }
        let end = start + parts.count
        var result: [String: JSONValue] = ["status": .string("ok"), "abilities": .array(parts),
            "count": .int(Int64(parts.count)), "total": .int(Int64(rows.count)), "offset": .int(Int64(start)),
            "has_more": .bool(end < rows.count), "next_offset": end < rows.count ? .int(Int64(end)) : .null,
            "next_call": end < rows.count ? .object(["action": .string("ability.list"), "args": .object(["offset": .int(Int64(end))])]) : .null]
        if start == 0 {
            let byKind = try Dictionary(grouping: rows) { try JSONRow(.object($0)).string("kind") }
            result["kind_totals"] = .object(byKind.mapValues { .int(Int64($0.count)) })
            result["state_totals_scope"] = .string("Abilities only. Pending versions and failed validations can overlap other states.")
            let abilities = byKind[AbilityStore.Kind.part.rawValue] ?? []
            let pending = abilities.compactMap { row in
                row["candidateDigest"]?.stringValue == nil ? nil : row["id"]?.stringValue
            }
            result.merge(Self.inventoryTotals(abilities, pendingIDs: pending)) { _, total in total }
        }
        return .object(result)
    }

    static func inventoryTotals(_ abilities: [[String: JSONValue]], pendingIDs: [String]) -> [String: JSONValue] {
        ["state_totals": .object([
            "active": .int(Int64(abilities.count { $0["status"] == .string("active") })),
            "pending": .int(Int64(pendingIDs.count)),
            "disabled": .int(Int64(abilities.count { $0["status"] == .string("disabled") })),
            "failed": .int(Int64(abilities.count { $0["status"] == .string("failed") || $0["validationErrors"]?.arrayValue?.isEmpty == false })),
        ]), "pending_ids": .array(pendingIDs.sorted().map(JSONValue.string))]
    }
}
