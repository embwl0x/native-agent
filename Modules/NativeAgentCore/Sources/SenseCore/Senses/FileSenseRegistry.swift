import CryptoKit
import Foundation
import NativeAgentCore
import OSLog
import PersistenceCore
import Synchronization
// Blueprint: | `FileSenseRegistry.swift` | AbilityStore projections and publication; locked helper lifetimes exclude read bookkeeping |

public final class FileSenseRegistry: Sendable {
    public let root: URL
    private static let logger = Logger(subsystem: "NativeAgent", category: "SenseRegistry")
    private struct HelperSelection {
        let metadata: JSONValue
        let identity = UUID().uuidString
    }
    // Access only under AbilityStore.withLock; reselecting the same version begins a new lifetime.
    nonisolated(unsafe) private static var helperSelections: [String: [String: HelperSelection]] = [:]

    struct Version: Sendable {
        var record: SenseRecord
        var files: [String]?
        var sourceFailure: String? = nil

        var presentationRecord: SenseRecord {
            var shown = record
            if let sourceFailure {
                if shown.status == .on { shown.status = .unavailable }
                shown.unavailableReason = sourceFailure
            }
            return shown
        }
    }

    struct Entry: Sendable {
        var id: String
        var current: Version
        var previous: Version?
        var versions: [Version] { [previous, current].compactMap { $0 } }

        var presentationRecord: SenseRecord {
            var shown = current.presentationRecord
            if let failure = previous?.sourceFailure {
                // A broken retained version must remain visible without disabling the selected one.
                shown.unavailableReason = [shown.unavailableReason, failure].compactMap { $0 }.joined(separator: "\n")
            }
            return shown
        }
    }

    final class PresentationSource: Sendable {
        let entries: [Entry]
        let bundledSources: [URL]
        let memo = Mutex<(senseAccounting: [String: JSONValue], stamps: [String], records: [SenseRecord])?>(nil)

        init(entries: [Entry]) {
            self.entries = entries
            bundledSources = entries.flatMap(\.versions).compactMap { version in
                let record = version.record
                guard record.language != .native, record.origin == .builtIn, record.candidateDigest == nil,
                      let entry = record.entry else { return nil }
                return BuiltInSenses.resourceRoot().appendingPathComponent(entry)
            }
        }
    }

    struct Store: Sendable {
        var senses: [Entry] = []
    }

    public init(dataRoot: URL) {
        root = CapabilityLifecycle.Store.senses.directory(in: dataRoot.standardizedFileURL.resolvingSymlinksInPath())
    }

    public var programs: OwnedProgramStore { OwnedProgramStore(root: root) }
    var abilities: AbilityStore { AbilityStore(dataRoot: root.deletingLastPathComponent()) }

    @concurrent public func candidate(
        _ input: SenseRecord,
        codeFiles: [String: Data],
        scope: String = "",
        header: [String: JSONValue] = [:], turn: Turn?
    ) async throws -> OwnedProgramStore.Candidate {
        let part = try AbilityStore.partHeader(header.merging(["reach": try .fromEncodable(input.reach)]) { first, _ in first })
        guard input.language == .javascript, let entry = input.entry,
              let bytes = codeFiles[entry], let code = String(data: bytes, encoding: .utf8) else {
            throw Self.failure("Authored senses require a JavaScript entry.")
        }
        let analysis = try await OwnedProgramRunner(dataRoot: root.deletingLastPathComponent()).analyze(code)
        guard analysis.names("read") else { throw Self.failure("A JavaScript sense needs read(request).") }
        return try await withStore { store in
            var record = input
            record.reach = try part["reach"]!.decoded(as: SenseReach.self)
            let previous = store.senses.first { $0.id == record.id }
            if input.origin == .shared, let previous {
                let current = previous.current.record
                guard current.origin == .shared, current.corner == input.corner else {
                    throw Self.failure("Import would replace a locally owned sense or a different corner.")
                }
            }
            record.version = try CapabilityLifecycle.nextVersion(previous?.versions.map(\.record.version) ?? [], requested: input.version)
            if previous?.current.record.origin == .shared {
                record.origin = .shared
            }
            record.candidateDigest = nil
            record.uses = 0; record.corrections = 0; record.lastUsedAt = nil
            let files = codeFiles.keys.sorted()
            try Self.validate(Version(record: record, files: files))
            for (name, bytes) in codeFiles { try Self.validateCode(name, bytes: bytes) }
            guard codeFiles.values.reduce(0, { $0 + $1.count }) <= Self.maximumCodeBytes else { throw Self.failure("Sense source exceeds the size limit.") }
            let candidate = try OwnedProgramStore.Candidate(program: OwnedProgram(kind: .sense, id: record.id,
                version: String(record.version), source: code, entry: .sense, reach: record.reach, analysis: analysis),
                manifest: .object(["record": try .fromEncodable(record), "scope": .string(scope),
                                   "files": try .fromEncodable(codeFiles.filter { $0.key != entry })].merging(part) { _, value in value }),
                fixtures: .array([]), dependencyShapes: .object([:]), prior: try Self.selection(store, corner: record.corner))
            try self.programs.stage(candidate, turn: turn)
            return (false, candidate)
        }
    }

    public static func record(_ candidate: OwnedProgramStore.Candidate) throws -> SenseRecord {
        guard case .object(let fields) = candidate.manifest, let value = fields["record"], candidate.program.kind == .sense else {
            throw failure("Sense candidate metadata is missing.")
        }
        var record = try JSONDecoder().decode(SenseRecord.self, from: value.serializedData(pretty: false))
        record.candidateDigest = candidate.digest
        return record
    }

    @concurrent public func keep(_ candidate: OwnedProgramStore.Candidate, key: SymmetricKey, scope: String, turn: Turn?) async throws -> (SenseRecord, String) {
        guard case .object(let manifest) = candidate.manifest, manifest["scope"] == .string(scope),
              case .object(let proof) = try programs.proof(candidate, key: key),
              case .array(let receipts)? = proof["receipts"], case .object(let receipt)? = receipts.first,
              let page = receipt["page"] else { throw Self.failure("Try this exact sense in this conversation before keeping it.") }
        let shown = try page.decoded(as: NativePage.self)
        var record = try Self.record(candidate)
        record.verbs = Array(Set(shown.things.flatMap(\.verbs))).sorted()
        record.status = .on; record.enabledAt = Date()
        let published = record
        try await withStore(enabling: true, turn: turn) { store in
            _ = try self.programs.proof(candidate, key: key)
            guard try Self.selection(store, corner: published.corner) == candidate.prior else {
                throw Self.failure("The place's sense changed or is switched off. Read it and try again after restoring it.")
            }
            try Self.insert(published, files: self.sourceFiles(published).keys.sorted(), into: &store, turn: turn)
            return (true, ())
        }
        return (record, SenseDoor.render(shown, provenance: SenseProvenance(record: record)))
    }

    static func selection(_ store: Store, corner: SenseCorner) throws -> JSONValue {
        try .fromEncodable(store.senses.filter { $0.versions.contains { $0.record.corner == corner } }.map { entry in
            let record = entry.current.record
            return ["id": JSONValue.string(entry.id), "version": .int(Int64(entry.current.record.version)),
                    "status": .string(record.status.rawValue),
                    "enabled": try JSONValue.fromEncodable(record.enabledAt), "disabledBy": try JSONValue.fromEncodable(record.disabledBy)]
        })
    }

    public func sense(for corner: SenseCorner) async throws -> SenseRecord? {
        try await allChecked().first { $0.corner.key == corner.key && $0.status == .on }
    }

    public func all() async throws -> [SenseRecord] { try await allChecked() }

    /// Surface reads must not reconcile helper lifetimes.
    public func presentationRecords() throws -> [SenseRecord] {
        try abilities.withCatalog { try presentationRecords($0) }
    }
    package func presentationRecords(_ part: AbilityStore.SelectedPart) throws -> [SenseRecord] {
        try part.sensePresentationRecords(registry: self, abilities: abilities)
    }
    package func presentationRecords(_ snapshot: AbilityStore.CatalogSnapshot) throws -> [SenseRecord] {
        let source = try senseSource(snapshot)
        let defaults = try BuiltInSenses.defaults()
        var senseAccounting: [String: JSONValue] = [:]
        for entry in source.entries {
            if let row = snapshot.accounting.rows[entry.id] { senseAccounting[entry.id] = row }
        }
        for version in defaults where senseAccounting[version.record.id] == nil {
            if let row = snapshot.accounting.rows[version.record.id] { senseAccounting[version.record.id] = row }
        }
        func sourceStamps() -> [String]? {
            try? [AbilityStore.fileRevision(signingKeyPath)] + source.bundledSources.map {
                try AbilityStore.fileRevision($0.resolvingSymlinksInPath())
            }
        }
        let stamps = sourceStamps()
        if let stamps, let cached = source.memo.withLock({ $0 }),
           cached.senseAccounting == senseAccounting, cached.stamps == stamps {
            return cached.records
        }
        let store = try readStore(snapshot, defaults: defaults)
        let records = store.senses.map(\.presentationRecord)
        if let stamps, !store.senses.contains(where: { $0.current.sourceFailure != nil || $0.previous?.sourceFailure != nil }) {
            source.memo.withLock {
                guard sourceStamps() == stamps else { return }
                $0 = (senseAccounting, stamps, records)
            }
        }
        return records
    }

    public func allChecked() async throws -> [SenseRecord] {
        try await withSelection { store, _ in
            (store, store.senses.map(\.presentationRecord).sorted { $0.id < $1.id })
        }
    }

    public func upsert(_ record: SenseRecord, codeFiles: [String: Data], turn: Turn?) async throws -> SenseRecord {
        if record.language == .native {
            return try await withStore(turn: turn) { store in
                var native = record
                native.version = try CapabilityLifecycle.nextVersion(
                    store.senses.first { $0.id == record.id }?.versions.map(\.record.version) ?? [],
                    requested: record.version
                )
                native = try Self.insert(native, files: [], into: &store, turn: turn)
                return (true, native)
            }
        }
        let candidate = try await candidate(record, codeFiles: codeFiles, turn: turn)
        let published = try Self.record(candidate)
        try await withStore(turn: turn) { store in
            _ = try self.programs.load(id: candidate.program.id, digest: candidate.digest)
            guard try Self.selection(store, corner: published.corner) == candidate.prior else { throw Self.failure("Sense changed before publication.") }
            try Self.insert(published, files: codeFiles.keys.sorted(), into: &store, turn: turn)
            return (true, ())
        }
        return published
    }

    /// Exclude read bookkeeping and captured views so reads cannot change helper lifetimes.
    public func lifecycleRead(id: String) async throws -> JSONValue {
        try await withSelection { store, _ in
            let entry = store.senses[try Self.index(id, in: store)]
            let versions = entry.versions.map(\.presentationRecord).sorted { $0.version > $1.version }
            let identity = JSONValue.object(["selected": .int(Int64(entry.current.record.version)), "versions": .array(versions.map {
                .object(["version": .int(Int64($0.version)), "digest": $0.candidateDigest.map(JSONValue.string) ?? .null,
                         "status": .string($0.status.rawValue),
                         "disabledBy": $0.disabledBy.map(JSONValue.string) ?? .null])
            })])
            let digest = SHA256.hash(data: try identity.serializedData(pretty: false)).prefix(6)
                .map { String(format: "%02x", $0) }.joined()
            func shown(_ record: SenseRecord) throws -> JSONValue {
                var row = try JSONValue.fromEncodable(record).objectValue ?? [:]
                row["corner_name"] = .string(record.corner.surfaceName)
                return .object(row)
            }
            return (store, .object(["status": .string("ok"),
                "current": try shown(entry.presentationRecord),
                "version": .string("senses/" + id + "@" + digest), "versions": .array(try versions.map(shown))]))
        }
    }

    public func drop(id: String, version: Int, preview: Bool = false, ownerAuthorized: Bool = false, turn: Turn?) async throws -> SenseRecord {
        let record = try await withStore(ownerAuthorized: ownerAuthorized, turn: turn) { store in
            let i = try Self.index(id, in: store)
            guard store.senses[i].current.record.version == version else { throw Self.failure("Sense changed; read its current version before dropping it.") }
            if store.senses[i].current.record.language != .native { _ = try self.sourceFiles(store.senses[i].current.record) }
            let record = store.senses[i].current.record
            let override = try self.abilities.read(id: id, slot: .current)
            guard record.origin != .builtIn || override != nil else {
                throw Self.failure("This sense is bundled with the app. Switch it off to stop using it.")
            }
            if !ownerAuthorized, CapabilityLifecycle.requiresOwnerToEnable(isOff: record.status == .off, disabledBy: record.disabledBy) {
                throw SenseFailure(code: "owners_call", message: "The user switched \(id) off, so dropping it is theirs: ask them. Nothing changed.")
            }
            store.senses.remove(at: i)
            return (!preview, record)
        }
        if !preview { SenseDoorViews.shared.forget(senseID: id) }
        return record
    }

    public func setStatus(id: String, version: Int, status: SenseStatus, preview: Bool = false,
                          ownerAuthorized: Bool = false, turn: Turn?) async throws -> SenseRecord {
        let record = try await withStore(ownerAuthorized: ownerAuthorized, enabling: status == .on, turn: turn) { store in
            let i = try Self.index(id, in: store)
            let current = store.senses[i].current.record
            guard store.senses[i].current.record.version == version else {
                throw Self.failure("This sense changed. Refresh the page before switching it.")
            }
            if status == .on, store.senses[i].current.record.language != .native {
                var resumed = store.senses[i].current.record
                resumed.status = .on
                _ = try self.sourceFiles(resumed)
            }
            store.senses[i].current.record.status = status
            // The user's off-switch belongs to the user; the agent's off-switch belongs to the agent.
            store.senses[i].current.record.disabledBy = status == .off ? (ownerAuthorized ? "owner" : "hers") : nil
            store.senses[i].current.record.unavailableReason = nil
            if status == .on {
                store.senses[i].current.record.enabledAt = Date()
                Self.displace(corner: store.senses[i].current.record.corner, except: id, in: &store)
            }
            do {
                store.senses[i].current.record = try CapabilityLifecycle.preservingOwnerOff(store.senses[i].current.record,
                    before: current, ownerAuthorized: ownerAuthorized, enabling: status == .on, preview: preview, turn: turn)
            } catch let error as NSError where error.domain == "CapabilityLifecycle" {
                throw SenseFailure(code: "owners_call", message: error.localizedDescription)
            }
            return (!preview, store.senses[i].current.record)
        }
        if !preview, status != .on { SenseDoorViews.shared.forget(senseID: id) }
        return record
    }

    public func markUnavailable(id: String, selection: String, reason: String) async throws -> Bool {
        let changed = try await withStore { store in
            // Reconcile under the publication lock so reports from replaced selections cannot mark their successors unavailable.
            if try self.selectHelpers(in: store)[id]?.identity != selection { return (false, false) }
            var fields = try self.abilities.states()[id]?.objectValue ?? [:]
            fields["unavailableReason"] = .string(reason)
            try self.abilities.saveState(id: id, fields: fields)
            return (false, true)
        }
        if changed { SenseDoorViews.shared.forget(senseID: id) }
        return changed
    }

    public func recordUse(senseID: String, version: Int, turn: Turn?) async throws {
        try await withStore(turn: turn) { store in
            let i = try Self.index(senseID, in: store)
            guard let record = store.senses[i].versions.first(where: { $0.record.version == version })?.record else {
                throw Self.failure("Sense version not found.")
            }
            let current = store.senses[i].current.record
            try self.abilities.recordRun(id: senseID, version: record.candidateDigest ?? String(version),
                receipt: .object(["status": .string("ok"), "read": .bool(true)]), nativeSense: JSONValue.fromEncodable(current), turn: turn)
            return (false, ())
        }
    }

    func withStore<T: Sendable>(
        ownerAuthorized: Bool = false, enabling: Bool = false, turn: Turn? = nil,
        _ body: @escaping @Sendable (inout Store) throws -> (Bool, T)
    ) async throws -> T {
        try await withSelection { before, defaults in
            var store = before
            let (changed, result) = try body(&store)
            if changed {
                try Self.validate(store)
                let checked = try CapabilityLifecycle.preservingOwnerOff(
                    .array(try store.senses.map { entry in try .fromEncodable(entry.current.record) }),
                    before: .array(try before.senses.map { entry in try .fromEncodable(entry.current.record) }),
                    ownerAuthorized: ownerAuthorized, senseRecords: true, turn: turn)
                let rows: [JSONValue] = try checked.arrayValue!.map { value in
                    let record = try value.decoded(as: SenseRecord.self)
                    var fields = value.objectValue!
                    if let bundled = defaults.first(where: { $0.record.id == record.id }),
                       try Self.metadata(record) == Self.metadata(bundled.record) {
                        fields["bundledDefault"] = .bool(true)
                    } else if try self.abilities.read(id: record.id, slot: .current) == nil,
                              try self.abilities.read(id: record.id, slot: .next) == nil,
                              defaults.contains(where: { $0.record.id == record.id }) {
                        fields["body"] = .string(try record.entry.map {
                            try String(contentsOf: BuiltInSenses.resourceRoot().appendingPathComponent($0), encoding: .utf8)
                        } ?? "")
                    }
                    return .object(fields)
                }
                try self.abilities.saveRegistry(.array(rows), kind: .sense, ownerAuthorized: ownerAuthorized, enabling: enabling, turn: turn)
            }
            return (try self.readStore(defaults: defaults), result)
        }
    }

    @concurrent private func withSelection<T: Sendable>(_ body: @Sendable (Store, [Version]) throws -> (Store, T)) async throws -> T {
        try Task.checkCancellation()
        let (result, retired) = try AbilityStore.withLock {
            let defaults = try BuiltInSenses.defaults()
            let previousSelections = unsafe Self.helperSelections[self.root.path] ?? [:]
            let (store, result) = try body(self.readStore(defaults: defaults), defaults)
            let selected = try self.selectHelpers(in: store)
            let retired = previousSelections.compactMap { id, previous in
                selected[id]?.identity == previous.identity ? nil : previous.identity
            }
            return (result, retired)
        }
        for selection in retired { await SensesHub.shared.runner?.retire(selection: selection) }
        return result
    }

    private func readStore(defaults: [Version]) throws -> Store {
        try abilities.withCatalog { try readStore($0, defaults: defaults) }
    }

    private func senseSource(_ snapshot: AbilityStore.CatalogSnapshot) throws -> PresentationSource {
        try snapshot.source.senseSource.read {
            let catalog = snapshot.catalog
            let entries = try catalog.files.filter { $0.kind == .sense && $0.metadata["record"]?.objectValue != nil }.map { file in
                func version(_ retained: AbilityStore.File) throws -> Version {
                    let fields = try abilities.record(retained, statistics: nil)
                    let record = try JSONDecoder().decode(SenseRecord.self, from: JSONValue.object(fields).serializedData(pretty: false))
                    return Version(record: record, files: nil)
                }
                return Entry(id: file.id, current: try version(file), previous: try catalog.retained[.previous]?[file.id].map(version))
            }
            return PresentationSource(entries: entries)
        }
    }

    private func readStore(_ snapshot: AbilityStore.CatalogSnapshot, defaults: [Version]) throws -> Store {
        let catalog = snapshot.catalog
        let entries = try senseSource(snapshot).entries
        func accounted(_ version: Version, fields: [String: JSONValue]?) throws -> Version {
            guard let fields else { return version }
            var version = version
            if let uses = fields["uses"] { version.record.uses = try uses.decodedExactly(as: Int.self) }
            if let corrections = fields["corrections"] { version.record.corrections = try corrections.decodedExactly(as: Int.self) }
            if let at = try AbilityStore.senseRecord(fields)["lastUsedAt"] {
                version.record.lastUsedAt = try at.decodedExactly(as: Date?.self)
            }
            if let reason = fields["unavailableReason"] {
                version.record.unavailableReason = try reason.decodedExactly(as: String?.self)
            }
            return version
        }
        var store = Store()
        for entry in entries {
            func checked(_ version: Version, _ slot: AbilityStore.Slot) -> Version {
                let record = version.record
                do {
                    let names = record.language == .native ? [] : try self.sourceFiles(record).keys.sorted()
                    return Version(record: record, files: names)
                } catch {
                    let failure = Self.failure("""
                        Sense \(entry.id), \(slot.rawValue) version \(record.version): \(error.localizedDescription) Saved source and authority were \
                        preserved.
                        """)
                    Self.report(failure)
                    // Keep lifecycle and authority intact; unavailable read presentation must not persist through sibling writes.
                    return Version(record: record, files: nil, sourceFailure: failure.message)
                }
            }
            let slot: AbilityStore.Slot = catalog.retained[.current]?[entry.id] == nil ? .next : .current
            let fields = try snapshot.accounting.redactedRows()[entry.id]?.objectValue
            var current = try accounted(entry.current, fields: fields)
            if current.record.status == .on, fields?["unavailableReason"] != nil { current.record.status = .unavailable }
            store.senses.append(Entry(id: entry.id, current: checked(current, slot), previous: entry.previous.map { checked($0, .previous) }))
        }
        let defaultIDs = Set(defaults.map { $0.record.id.lowercased() })
        for file in catalog.files where defaultIDs.contains(file.id.lowercased()) && file.kind != .sense {
            throw Self.failure("Ability id collision: \(file.id) is also a bundled sense.")
        }
        for version in defaults where !store.senses.contains(where: { $0.id == version.record.id }) {
            var current = try accounted(version, fields: catalog.states[version.record.id]?.objectValue)
            if current.record.status == .on, current.record.unavailableReason != nil { current.record.status = .unavailable }
            store.senses.append(Entry(id: version.record.id, current: current))
        }
        try Self.validate(store)
        return store
    }

    /// Capture live identity under the publication lock; caller-owned draft helpers never enter canonical retirement.
    func helperSelection(_ record: SenseRecord) throws -> String {
        let metadata = try Self.metadata(record)
        if record.status == .draft {
            return "draft:" + SHA256.hash(data: try metadata.serializedData(pretty: false))
                .map { String(format: "%02x", $0) }.joined()
        }
        return try AbilityStore.withLock {
            guard let selected = unsafe Self.helperSelections[root.path]?[record.id], selected.metadata == metadata else {
                throw CancellationError()
            }
            return selected.identity
        }
    }

    private func selectHelpers(in store: Store) throws -> [String: HelperSelection] {
        let previous = unsafe Self.helperSelections[root.path] ?? [:]
        var selected: [String: HelperSelection] = [:]
        for entry in store.senses {
            let record = entry.current.record
            if record.status == .on, entry.current.sourceFailure == nil {
                let metadata = try Self.metadata(record)
                if let current = previous[entry.id], current.metadata == metadata { selected[entry.id] = current }
                else { selected[entry.id] = HelperSelection(metadata: metadata) }
            }
        }
        unsafe Self.helperSelections[root.path] = selected
        return selected
    }

    static func metadata(_ record: SenseRecord) throws -> JSONValue {
        var fields = try JSONValue.fromEncodable(record).objectValue!
        if record.status == .unavailable, record.disabledBy != "owner" { fields["status"] = .string("on") }
        for key in ["uses", "corrections", "lastUsedAt", "unavailableReason"] { fields.removeValue(forKey: key) }
        return .object(fields)
    }

    @discardableResult
    static func insert(_ input: SenseRecord, files: [String], into store: inout Store, turn: Turn?) throws -> SenseRecord {
        let previous = store.senses.first { $0.id == input.id }
        let current = previous?.current.record
        let record = try CapabilityLifecycle.preservingOwnerOff(input, before: current, enabling: input.status == .on, turn: turn)
        guard !store.senses.contains(where: { $0.id != record.id && $0.id.lowercased() == record.id.lowercased() }) else {
            throw failure("Sense id conflicts with an existing folder's spelling.")
        }
        let version = Version(record: record, files: files)
        try validate(version)
        if record.status == .on { displace(corner: record.corner, except: record.id, in: &store) }
        if let i = store.senses.firstIndex(where: { $0.id == record.id }) {
            guard !store.senses[i].versions.contains(where: { $0.record.version == record.version }) else {
                throw failure("Sense version changed before publication.")
            }
            store.senses[i].previous = store.senses[i].current
            store.senses[i].current = version
        } else {
            store.senses.append(Entry(id: record.id, current: version))
        }
        try validate(store)
        return record
    }

    static func index(_ id: String, in store: Store) throws -> Int {
        guard let i = store.senses.firstIndex(where: { $0.id == id }) else { throw failure("Sense not found: \(id).") }
        return i
    }

    static func displace(corner: SenseCorner, except id: String, in store: inout Store) {
        for i in store.senses.indices where store.senses[i].id != id {
            if store.senses[i].current.record.corner.key == corner.key && store.senses[i].current.record.status == .on {
                store.senses[i].current.record.status = .off
            }
        }
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    static func failure(_ message: String) -> SenseFailure { SenseFailure(code: "registry_failure", message: message) }

    static func report(_ error: Error) {
        logger.error("Sense registry operation failed: \(String(describing: error), privacy: .private)")
    }
}
