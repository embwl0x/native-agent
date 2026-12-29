import CryptoKit
import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AbilityStore+Catalog.swift` | Checked inventory shared by part calls and redacted accounting projections |
extension AbilityStore {
    package typealias Catalog = (files: [File], retained: [Slot: [String: File]], states: [String: JSONValue])
    typealias RecordProjection = (file: File, fields: [String: JSONValue], paths: [URL])
    typealias Registry = (rows: [RecordProjection], paths: [URL])
    package struct CatalogSnapshot: Sendable {
        let files: Stamped<[EntryStamp], FileSnapshot>
        var source: FileSnapshot { files.value }
        package var isClean: Bool { source.inventory.damaged.isEmpty }
        let accounting: Accounting
        let accountingPlace: UInt64
        package var place: [UInt64] { [files.place, accountingPlace] }
        package var isSettled: Bool { source.hasCheckedSources }
        package var catalog: Catalog { (source.selected, source.retained, accounting.rows) }

        package func filesRevisionKeys() throws -> [String] {
            try source.revisionKeys.read { try files.revision.map { try $0.key() } }
        }
    }
    package struct SelectedPart: Sendable {
        package let row: [String: JSONValue]
        package let file: File?
        package let revision: [String]
        let files: Stamped<[EntryStamp], FileSnapshot>

        package func decodeCandidate(using store: OwnedProgramStore) throws -> OwnedProgramStore.Selection {
            guard let file else {
                throw AbilityStore.failure("Ability \(row["id"]?.stringValue ?? "") has no selected file.")
            }
            return try store.selection(file, in: files.value)
        }

        package func sensePresentationRecords(registry: FileSenseRegistry, abilities: AbilityStore) throws -> [SenseRecord] {
            let accounting = try abilities.accountingSnapshot()
            return try registry.presentationRecords(CatalogSnapshot(files: files, accounting: accounting.value, accountingPlace: accounting.place))
        }
    }
    package func withCatalog<Value>(_ body: (CatalogSnapshot) throws -> Value) throws -> Value {
        try readSettled { files in
            let accounting = try accountingSnapshot()
            return try body(CatalogSnapshot(files: files, accounting: accounting.value, accountingPlace: accounting.place))
        }
    }
    package func publishCatalogProjection(revision: [String], _ publish: () -> Void) throws {
        try Self.withLock {
            guard try self.revision() == revision else { return }
            publish()
        }
    }
    public func catalog() throws -> (files: [File], retained: [Slot: [String: File]], states: [String: JSONValue]) {
        try withCatalog { $0.catalog }
    }
    package typealias TurnProgramSelection = (file: File?, trial: JSONValue?, trialError: String?)

    package func turnProgram(_ id: String, in snapshot: CatalogSnapshot) throws -> TurnProgramSelection {
        let file = try snapshot.source.file(id: id, slot: .current, in: self)
        guard let file, let trial = snapshot.accounting.rows[id]?.objectValue?["trial"] else { return (file, nil, nil) }
        guard let version = trial.objectValue?["version"]?.stringValue, !version.isEmpty else {
            return (file, nil, "The retained trial has no readable version in \(Self.runsPath).")
        }
        guard version == file.bodyDigest else {
            return (file, nil, "The retained trial belongs to a different turn-program version.")
        }
        return (file, trial, nil)
    }
    public func registry(kind: Kind? = nil) throws -> JSONValue {
        try withCatalog { try registry($0, kind: kind) }
    }
    package func selectedPart(_ id: String) throws -> (row: [String: JSONValue], file: File?, revision: [String])? {
        try selectedPartSnapshot(id).map { ($0.row, $0.file, $0.revision) }
    }
    package func selectedPartSnapshot(_ id: String) throws -> SelectedPart? {
        try readSettled { try selectedPart(id, in: $0) }
    }
    private func partRecord(_ id: String, in source: FileSnapshot) throws -> (record: RecordProjection, current: File?)? {
        if let damage = source.inventory.damaged.first(where: { $0.id == id && $0.slot == .current }) { throw damage.failure }
        guard let projection = source.partRows[id] else { return nil }
        let current = try source.file(id: id, slot: .current, in: self)
        guard let file = current ?? source.retained[.next]?[id] else { return nil }
        let part = try projection.read { try projectedRecord(file, source: source, kind: .part) }
        try checkPaths(part.paths)
        guard part.fields["id"] == .string(id) else { return nil }
        return (part, current)
    }
    private func selectedPart(_ id: String, in files: Stamped<[EntryStamp], FileSnapshot>) throws -> SelectedPart? {
        let source = files.value
        guard let (part, current) = try partRecord(id, in: source) else { return nil }
        var row = part.fields
        if let name = row["name"], name.stringValue == nil {
            row["name"] = .string("\(id) (name unavailable)")
            row["status"] = .string("unavailable")
            row["unavailableReason"] = .string("Part \(id) has an invalid name field; expected a string. Repair name in its retained header.")
        }
        let revision = try source.revisionKeys.read { try files.revision.map { try $0.key() } }
        return SelectedPart(row: row, file: current, revision: revision, files: files)
    }
    private func checkedRecords(_ snapshot: CatalogSnapshot, kind: Kind?) throws -> [RecordProjection] {
        guard let registry = snapshot.source.registries[kind] else { throw Self.failure("Missing ability registry projection.") }
        let result = try registry.read {
            let selected = snapshot.source.selected.filter { kind == nil || ($0.kind == kind && Self.isPublished($0)) }
            let records = try selected.map { file in
                if kind == .part, let part = snapshot.source.partRows[file.id] {
                    return try part.read { try projectedRecord(file, source: snapshot.source, kind: kind) }
                }
                return try projectedRecord(file, source: snapshot.source, kind: kind)
            }
            return (records, records.flatMap(\.paths))
        }
        try checkPaths(result.paths)
        return result.rows
    }
    private func checkedHeader(_ record: RecordProjection, in snapshot: CatalogSnapshot,
                               counts: [String: JSONValue]? = nil) throws -> [String: JSONValue] {
        if record.fields["runs"] != nil, snapshot.accounting.rows[record.file.id]?.objectValue?["runs"] == nil {
            _ = try overlay(nil, on: record.fields, file: record.file, previous: snapshot.source.retained[.previous]?[record.file.id])
        }
        let fields = counts.map { counted($0[record.file.id], on: record.fields, file: record.file).row } ?? record.fields
        return try Parts.readRow(fields)
    }
    package func partCallRows(named name: String? = nil) throws -> [[String: JSONValue]] {
        try withCatalog { snapshot in
            if let name, let (record, _) = try partRecord(name, in: snapshot.source) {
                return [try checkedHeader(record, in: snapshot)]
            }
            return try checkedRecords(snapshot, kind: .part).map { try checkedHeader($0, in: snapshot) }
        }
    }
    package func reading(_ name: String, in snapshot: CatalogSnapshot) throws -> [String: JSONValue]? {
        let records = try checkedRecords(snapshot, kind: nil)
        guard let record = Parts.match(name, in: records, fields: { $0.fields }) else { return nil }
        return try reading(record, in: snapshot, stats: snapshot.accounting.redactedRows())
    }
    private func reading(_ record: RecordProjection, in snapshot: CatalogSnapshot, stats: [String: JSONValue]) throws -> [String: JSONValue] {
        let fields = try overlay(stats[record.file.id], on: record.fields, file: record.file,
            previous: snapshot.source.retained[.previous]?[record.file.id])
        return try Parts.readRow(fields)
    }
    package func listing(offset: Int, limit: Int, versioned: Bool) throws
        -> (rows: [[String: JSONValue]], page: Range<Int>, version: String?) {
        try withCatalog { snapshot in
            let records = try checkedRecords(snapshot, kind: nil)
            let stats = try snapshot.accounting.redactedRows()
            let start = min(max(0, offset), records.count)
            let page = start..<(start + min(max(0, limit), records.count - start))
            let rows = try records.enumerated().map { index, record in
                if !page.contains(index), record.file.kind != .sense {
                    return try checkedHeader(record, in: snapshot, counts: versioned ? stats : nil)
                }
                return try reading(record, in: snapshot, stats: stats)
            }
            guard versioned else { return (rows, page, nil) }
            let keys: Set<String> = ["id", "kind", "version", "name", "description", "status", "unavailableReason",
                "language", "callable", "codeFingerprint", "candidateDigest", "validationErrors", "run_counts", "lastUsedAt"]
            let revisions = zip(records, rows).map { record, row -> JSONValue in
                var revision = row.filter { keys.contains($0.key) }
                revision["body"] = .string(record.file.bodyDigest)
                return .object(revision)
            }
            let digest = try JSONValue.array(revisions).serializedSHA256()
            return (rows, page, "tools@" + digest.prefix(12))
        }
    }
    package func registry(_ snapshot: CatalogSnapshot, kind: Kind?) throws -> JSONValue {
        .array(try records(kind: kind, snapshot: snapshot).map(JSONValue.object))
    }
    func records(kind: Kind?, snapshot: CatalogSnapshot?) throws -> [[String: JSONValue]] {
        guard let snapshot else { return try withCatalog { try records(kind: kind, snapshot: $0) } }
        let stats = try snapshot.accounting.redactedRows()
        return try checkedRecords(snapshot, kind: kind).map { record in
            try overlay(stats[record.file.id], on: record.fields, file: record.file, previous: snapshot.source.retained[.previous]?[record.file.id])
        }
    }
    private func projectedRecord(_ file: File, source: FileSnapshot, kind: Kind?) throws -> RecordProjection {
        var paths: [URL] = []
        var row = baseRecord(file)
        var versions: [JSONValue] = []
        if let previous = source.retained[.previous]?[file.id], let digest = identity(previous) {
            row["previousVersion"] = .string(digest); versions.append(.string(digest))
        }
        if let digest = identity(file) { versions.append(.string(digest)) }
        row["versions"] = .array(versions)
        if file.kind != .part { return (file, row, paths) }
        if file.pathExtension == "md" { row["callable"] = .bool(false) }
        else if let entry = file.metadata["candidate"]?.objectValue?["program"]?.objectValue?["entry"]?.stringValue,
              let selectedEntry = OwnedProgram.Entry(rawValue: entry) {
            row["callable"] = .bool(selectedEntry.callable)
        } else {
            row["status"] = .string("unavailable")
            row["unavailableReason"] = .string("Part \(file.id) has no sealed entry.")
            return (file, row, paths)
        }
        row.removeValue(forKey: "keepReview")
        var reviewFile = file
        if let next = source.retained[.next]?[file.id], let digest = identity(next) {
            reviewFile = next
            row.merge((next.metadata["record"]?.objectValue ?? [:]).filter { Self.pending.contains($0.key) || $0.key == "updatedAt" }) { _, new in new }
            row["candidateDigest"] = .string(digest)
            row["candidate_validation_evidence"] = Self.validationEvidence(next.metadata["proof"], fixtures: next
                .metadata["candidate"]?.objectValue?["fixtures"])
            if let status = Self.validationStatus(next.metadata["proof"]) { row["candidateValidation"] = .string(status) }
        } else {
            for key in Self.pending { row.removeValue(forKey: key) }
            if let status = Self.validationStatus(file.metadata["proof"]) { row["candidateValidation"] = .string(status) }
        }
        if kind == .part {
            if reviewFile.pathExtension == "js", let digest = identity(reviewFile),
               let candidate = reviewFile.metadata["candidate"]?.objectValue,
               let manifest = candidate["manifest"]?.objectValue {
                row["keepReview"] = .object(["version": .string(digest),
                    "description": manifest["description"] ?? .null,
                    "reach": reviewFile.part["reach"] ?? .null, "code": .string(reviewFile.body),
                    "manifest": .object(manifest), "program": candidate["program"] ?? .null,
                    "fixtures": candidate["fixtures"] ?? .array([]),
                    "dependencyShapes": candidate["dependencyShapes"] ?? .null,
                    "prior": candidate["prior"] ?? .null])
            }
            if source.retained[.current]?[file.id] != nil {
                let url = root.appendingPathComponent(try Self.fileName(id: file.id, slot: .current, pathExtension: file.pathExtension))
                paths.append(url)
                row["activePath"] = .string(url.path)
            }
            if let next = source.retained[.next]?[file.id] {
                let url = root.appendingPathComponent(try Self.fileName(id: file.id, slot: .next, pathExtension: next.pathExtension))
                paths.append(url)
                row["proposalPath"] = .string(url.path)
            }
        }
        return (file, row, paths)
    }
    static func isPublished(_ file: File) -> Bool {
        file.kind == .turn || file.metadata["record"]?.objectValue != nil
    }

    public func saveRegistry(_ value: JSONValue, kind: Kind, ownerAuthorized: Bool = false, enabling: Bool = false, turn: Turn?) throws {
        try Self.withLock {
            let (catalog, before) = try withCatalog { ($0.catalog, try registry($0, kind: kind)) }
            let checked = try CapabilityLifecycle.preservingOwnerOff(value, before: before, ownerAuthorized: ownerAuthorized,
                enabling: enabling, senseRecords: kind == .sense, turn: turn)
            guard let values = checked.arrayValue, values.allSatisfy({ $0.objectValue != nil }) else { throw Self.failure("Invalid ability records.") }
            let publications = try values.compactMap(\.objectValue).map { input in
                guard let id = input["id"]?.stringValue else { throw Self.failure("An ability record has no id.") }
                _ = try path(id: id)
                let current = catalog.retained[.current]?[id], next = catalog.retained[.next]?[id]
                let target = kind == .sense ? input["candidateDigest"]?.stringValue : input["codeFingerprint"]?.stringValue
                return (input: input, id: id, current: current, next: next, promote: target != nil && target == next.flatMap(identity) ? next : nil)
            }
            if enabling || publications.contains(where: { $0.promote != nil }) {
                try CapabilityLifecycle.requireKeep(ownerAuthorized: ownerAuthorized || CapabilityLifecycle.keepAuthority(dataRoot))
            }
            var stats = catalog.states
            let ids = Set(publications.map(\.id))
            for file in catalog.files where file.kind == kind && Self.isPublished(file) && !ids.contains(file.id) {
                try remove(id: file.id, ownerAuthorized: ownerAuthorized, turn: turn)
                stats.removeValue(forKey: file.id)
            }
            for (input, id, current, next, promote) in publications {
                if kind == .sense {
                    var accounting = stats[id]?.objectValue ?? [:]
                    for key in ["uses", "corrections", "lastUsedAt", "unavailableReason"] { accounting[key] = input[key] }
                    if stats[id] != nil || !accounting.isEmpty { stats[id] = .object(accounting) }
                }
                if input["bundledDefault"] == .bool(true) { continue }
                var slot: Slot = .current
                var file: File
                if let promote {
                    if let current { try writeFile(current, slot: .previous) }
                    file = promote
                } else if let current { file = current }
                else if let next { file = next; slot = .next }
                else {
                    file = try File(id: id, kind: kind, metadata: ["record": .object(input)], body: input["body"]?.stringValue ?? "",
                                pathExtension: "js")
                }
                var row = Self.storedRecord(input, kind: kind)
                if kind == .sense, row["status"] == .string("unavailable"),
                   let saved = current?.metadata["record"]?.objectValue, saved["status"] == .string("on") {
                    row["status"] = .string("on"); row["disabledBy"] = saved["disabledBy"]
                }
                if kind != .sense, promote == nil, let current, var proposal = next {
                    let priorProposal = proposal.metadata["record"]?.objectValue ?? [:]
                    let changed = row.filter { Self.pending.contains($0.key) } != priorProposal.filter { Self.pending.contains($0.key) }
                    proposal.metadata["record"] = .object(row)
                    if proposal != next { try write(proposal, slot: .next, turn: turn) }
                    if changed, let selected = current.metadata["record"]?.objectValue { row = selected }
                    else if row["updatedAt"] == priorProposal["updatedAt"] { row["updatedAt"] = current.metadata["record"]?.objectValue?["updatedAt"] }
                    for key in Self.pending { row.removeValue(forKey: key) }
                }
                if kind != .sense, slot == .current { for key in Self.pending { row.removeValue(forKey: key) } }
                file.metadata["record"] = .object(row)
                if (slot == .current ? current : next) != file { try write(file, slot: slot, turn: turn) }
                if promote != nil { try remove(id: id, slot: .next, turn: turn) }
            }
            try writeState(stats)
        }
    }
    static func storedRecord(_ input: [String: JSONValue], kind: Kind) -> [String: JSONValue] {
        input.filter { !statistics.contains($0.key) && !projections.contains($0.key)
            && !partKeys.contains($0.key)
            && !["kind", "permissions", "bundledDefault", "body", "run_counts", "callable", "validationStatus"].contains($0.key)
            && (kind == .sense || $0.key != "version") }
    }
    public static func senseRecord(_ input: [String: JSONValue]) throws -> [String: JSONValue] {
        var row = input
        if case .string(let at)? = row["lastUsedAt"] {
            row["lastUsedAt"] = .double(try Date(at, strategy: .iso8601).timeIntervalSinceReferenceDate)
        }
        return row
    }
    public func record(_ file: File, statistics: JSONValue?) throws -> [String: JSONValue] {
        try overlay(statistics.map { Self.publishedStatistics(Self.redactedEvidence($0)) }, on: baseRecord(file), file: file, previous: nil)
    }
    private func baseRecord(_ file: File) -> [String: JSONValue] {
        var row = file.record
        row["validation_evidence"] = Self.validationEvidence(file.metadata["proof"], fixtures: file.metadata["candidate"]?.objectValue?["fixtures"])
        if let status = Self.validationStatus(file.metadata["proof"]) { row["validationStatus"] = .string(status) }
        return row
    }
    static func publishedStatistics(_ value: JSONValue) -> JSONValue {
        var statistics = (value.objectValue ?? [:]).filter { Self.statistics.contains($0.key) }
        if case .object(var last)? = statistics["lastRun"], case .array(let calls)? = last["calls"] {
            last["calls"] = .array(calls.map(CallLedger.published))
            statistics["lastRun"] = .object(last)
        }
        return .object(statistics)
    }
    private func counted(_ statistics: JSONValue?, on fields: [String: JSONValue], file: File)
        -> (row: [String: JSONValue], evidence: [String: JSONValue], use: [String: JSONValue]) {
        var row = fields
        if let statistics = statistics?.objectValue {
            row.merge(statistics) { _, new in new }
            if file.kind == .part, fields["status"] == .string("unavailable"), let reason = fields["unavailableReason"] {
                row["unavailableReason"] = reason
            }
        }
        let evidence = row["runs"]?.objectValue?["versions"]?.objectValue ?? [:]
        let use = evidence[versionKey(file)]?.objectValue ?? [:]
        row["run_counts"] = .object(["all_versions": row["useCount"] ?? .int(0), "current_version": use["count"] ?? .int(0)])
        return (row, evidence, use)
    }
    private func overlay(_ statistics: JSONValue?, on fields: [String: JSONValue], file: File, previous: File?) throws -> [String: JSONValue] {
        let (countedRow, evidence, use) = counted(statistics, on: fields, file: file)
        var row = countedRow
        var runTotals = use.filter { (["count"] + Self.runOutcomes).contains($0.key) }
        runTotals["count"] = use["count"] ?? .int(0)
        var versions: [JSONValue] = []
        for (retained, slot) in [(file, "current")] + (previous.map { [($0, "previous")] } ?? []) {
            let key = versionKey(retained)
            guard let ran = evidence[key]?.objectValue, !versions.contains(where: { $0.objectValue?["version"] == .string(key) }) else { continue }
            let failed = try Self.outcomeCount(ran, at: "learned.versions.\(key)", names: ["error", "cut"])
            versions.append(.object(["version": .string(key), "slot": .string(slot), "uses": ran["count"] ?? .int(0), "ok": ran["ok"] ?? .int(0),
                "surprise": .object((ran["surprise"]?.objectValue ?? [:]).merging(["failed": .int(failed)]) { _, new in new }),
                "rounds": ran["rounds"] ?? .object([:])]))
        }
        row["learned"] = .object(["declared": file.metadata["learned"] ?? .null,
            "use": .object(["version": .string(identity(file) ?? file.bodyDigest), "scope": .string("current_version"),
                "basis": .string("gated_execution"),
                "scope_limit": .int(Int64(CapabilityLifecycle.inputLimit)),
                "run_totals": .object(runTotals),
                "operations": use["operations"] ?? .object([:]),
                "rounds_per_use": use["rounds"] ?? .object([:])]),
            "versions": .array(versions), "trial": row["trial"] ?? .null, "trials": row["trials"] ?? .array([])])
        if file.kind == .sense {
            row["uses"] = row["uses"] ?? .int(0); row["corrections"] = row["corrections"] ?? .int(0)
            if row["status"] == .string("on"), row["unavailableReason"] != nil { row["status"] = .string("unavailable") }
            row = try Self.senseRecord(row)
        }
        return row
    }
    static func redactedEvidence(_ value: JSONValue) -> JSONValue {
        var strings: [Data: String] = [:]
        return value.mapStrings { text in
            let bytes = Data(text.utf8)
            if let cached = strings[bytes] { return cached }
            let redacted = ContextSecretContentPolicy.redactedFragment(text)
            strings[bytes] = redacted
            return redacted
        }
    }
    static func inputDescription(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields): return .object(Dictionary(uniqueKeysWithValues: fields.map { key, value in
            (key, TurnSecretRedactor.isCredentialName(key) ? .string("[redacted]") : inputDescription(value))
        }))
        case .array(let values): return .array(values.prefix(CapabilityLifecycle.inputLimit).map(inputDescription))
        case .string(let text): return .string(String(ContextSecretContentPolicy.redactedFragment(text).prefix(128)))
        default: return value
        }
    }
    private static func validationStatus(_ value: JSONValue?) -> String? {
        guard let proof = value?.objectValue else { return nil }
        if proof["domain"] == .string("owned-program-seed") { return "bundled" }
        if proof["domain"] == .string("owned-program-kept") { return "kept" }
        if proof["domain"] == .string("owned-program-validation"), proof["receipts"]?.arrayValue?.isEmpty == false {
            return proof["tape"] != nil ? "replayed" : "rehearsed"
        }
        return "unvalidated"
    }
    public static func validationEvidence(_ value: JSONValue?, fixtures: JSONValue?) -> JSONValue {
        let proof = value?.objectValue ?? [:]
        let fixtures = (proof["capturedFixtures"] ?? fixtures)?.arrayValue ?? []
        let status = validationStatus(value)
        let kind: String = status == "rehearsed" ? "rehearsal" : status == "replayed" ? "tape_replay" : status ?? "unvalidated"
        let tape: JSONValue = proof["tape"] ?? .null
        return .object(["kind": .string(kind),
            "behavioral": .bool(false), "candidate": proof["candidate"] ?? .null, "tape": tape,
            "inputs": .array(proof.isEmpty ? [] : fixtures.compactMap { $0.objectValue?["input"] }.map(inputDescription)),
            "runs": .array((proof["receipts"]?.arrayValue ?? []).map { receipt in
                let fields = receipt.objectValue ?? [:]
                return .object(["input": inputDescription(fields["input"] ?? (fixtures.count == 1 ? fixtures[0].objectValue?["input"] ?? .null : .null)),
                    "status": fields["status"] ?? .null,
                    "calls": .array((fields["calls"]?.arrayValue ?? []).map {
                        .object(($0.objectValue ?? [:]).filter { ["call", "line", "status"].contains($0.key) }
                            .mapValues { if case .string(let text) = $0 { .string(ContextSecretContentPolicy.redactedFragment(text)) } else { $0 } }) })])
            })])
    }
}
