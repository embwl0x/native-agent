import Synchronization
import SenseCore
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import os
// Blueprint: | `SurfaceLayoutStore.swift` | Read, check and write versioned surface layout snapshots |

public enum SurfaceLayoutStore {
    public static let writeArgumentSchema: JSONValue = {
        func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
            .object(["type": .string("object"), "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false)])
        }
        let text = ToolSchema.strSchema()
        let page = object(["name": .object(["type": .string("string"),
                "pattern": .string("^" + SurfaceLayout.pagePrefix + "[a-z][a-z0-9-]{1,31}$")]),
            "hidden": ToolSchema.boolSchema(), "expanded": .object(["type": .string("null")])], required: ["name", "hidden"])
        let surfaces = Dictionary(uniqueKeysWithValues: SurfaceLayout.vocabulary.map { surface, _, blocks in
            (surface, JSONValue.object(["type": .string("array"), "items": .object(["oneOf": .array(blocks.map { block -> JSONValue in
                let folds = SurfaceLayout.folds.contains(surface + "." + block.name)
                return object(["name": .object(["const": .string(block.name)]), "hidden": ToolSchema.boolSchema(),
                    "expanded": folds ? ToolSchema.boolSchema() : .object(["type": .string("null")])],
                    required: ["name", "hidden"] + (folds ? ["expanded"] : []))
            } + (SurfaceLayout.pageSurfaces.contains(surface) ? [page] : []))])]))
        })
        let profile = object(["hidden": .object(["type": .string("array"), "items": text])], required: ["hidden"])
        let profiles = SurfaceLayout.seed(from: "", at: "").profiles.keys.sorted()
        return object(["layoutVersion": ToolSchema.intSchema(minimum: 1), "seededFrom": text, "updatedAt": text,
            "source": text, "digest": text, "surfaces": object(surfaces),
            "profiles": object(Dictionary(uniqueKeysWithValues: profiles.map { ($0, profile) })),
            "phone": ToolSchema.enumStringSchema(profiles)])
    }()

    private struct Loaded: Sendable {
        var root: URL
        var availability: SurfaceLayoutAvailability
        var stamp: SnapshotTailOpLog.FileStamp?
    }

    private static let loaded = Mutex<[String: Loaded]>([:])

    public static func layout(dataRoot: URL) -> SurfaceLayoutAvailability { withLoaded(dataRoot) { $0.availability } }

    public static var profile: String? { UserDefaults.standard.string(forKey: "nativeagent.viewMode") }

    public static func read(dataRoot: URL) -> JSONValue {
        withLoaded(dataRoot) { state in
            if let failure = state.availability.failure { return failureResult(failure) }
            do {
            let layout = try state.availability.get()
            return try LayoutAnswer(layout: JSONValue.fromEncodable(layout), version: version(layout), showing: profile,
                                    blocks: blockVocabulary, profiles: SurfaceLayout.profilesAbout,
                                    previous: try? readDocument(previous(state.root)), path: file(state.root).path).answer(status: "ok")
            } catch { return failureResult(storageFailure(file(state.root), error)) }
        }
    }

    public static func write(_ document: JSONValue, expectedVersion: String, dataRoot: URL, undoing receipt: JSONValue? = nil) -> JSONValue {
        guard case .object(let parts) = document else {
            return refused("invalid_layout", "layout is an object: layout.read's layout, or only the surfaces, profiles or phone it changes.")
        }
        do { try document.validate(schema: writeArgumentSchema) }
        catch { return refused("invalid_layout", "layout doesn't match its declared shape: \(error). Start from layout.read's layout.") }
        return withLoaded(dataRoot) { state in
            let file = file(state.root)
            do {
                return try CredentialFileLock.withLock(file) {
                    refresh(&state)
                    if let failure = state.availability.failure { return failureResult(failure) }
                    let layout = try state.availability.get()
                    let currentVersion = try version(layout)
                    if let held = receipt?.objectValue {
                        guard try version(validated(file: file)) == currentVersion, held["version"] == .string(currentVersion) else {
                            return refused("stale_layout", "The layout changed after that receipt.")
                        }
                        guard let prior = try? validated(file: previous(state.root)),
                              held["before"] == .string(try version(prior)), try validated(document) == prior else {
                            return refused("undo_unavailable", "I no longer have that layout.")
                        }
                    }
                    guard expectedVersion == currentVersion else {
                        return refused("stale_layout", """
                            That layout was read at version \(expectedVersion.isEmpty ? "(none given)" : expectedVersion); it is at \(currentVersion) now, by \
                            a write or a hand edit. Read it again with layout.read.
                            """)
                    }
                    guard case .object(var merged) = try JSONValue.fromEncodable(layout) else { return refused("write_failed", "The layout could not be read.")
                        }
                    for (key, value) in parts {
                        if case .object(let named) = value, case .object(var current)? = merged[key] {
                            current.merge(named) { $1 }
                            merged[key] = .object(current)
                        } else { merged[key] = value }
                    }
                    let given: SurfaceLayout
                    do { given = try validated(receipt == nil ? .object(merged) : document) }
                    catch { return refused("invalid_layout",
                        "layout doesn't match a layout's shape: \(error). Start from layout.read's layout and change only what you mean to.") }
                    let placed = SurfaceLayout.pageSurfaces.sorted().flatMap { surface -> [String] in
                        let before = Set((layout.surfaces[surface] ?? []).map(\.name))
                        return (given.surfaces[surface] ?? []).filter { !before.contains($0.name) }.compactMap { SurfaceLayout.ownPage(surface, $0.name) }
                    }
                    if !placed.isEmpty {
                        let own = try ownPages(dataRoot: state.root)
                        if let missing = placed.first(where: { !own.contains($0) }) {
                            return refused("not_own_page", """
                                page:\(missing) names no page of the agent's own now: no active part has the face \
                                {projection:true, page:"\(missing)"}. Nothing was written.
                                """, instruction: """
                                    Save and turn on a part whose face is {projection:true, page:"\(missing)"} with ability.save, then place \
                                    page:\(missing); app {} lists the agent's own pages.
                                    """, next: .object(["tool": .string("app"), "input": .object([:])]))
                        }
                    }
                    let givenContent = try content(given)
                    let restored: Int?
                    if let old = try? validated(file: previous(state.root)), try content(old) == givenContent {
                        restored = old.layoutVersion
                    } else { restored = nil }
                    let changed = try JSONValue.differences(content(layout), givenContent)
                    guard !changed.isEmpty else {
                        return try LayoutWritten(changed: false, version: currentVersion, fieldsChanged: [],
                                                 detail: "That is the layout as it is. Nothing was written.").answer(status: "no_change")
                    }
                    let saved = try commit(given, over: &state, source: "agent")
                    guard try version(validated(file: file)) == version(saved) else {
                        throw ToolFailureError("I couldn't confirm the saved layout.", effects: .unknown)
                    }
                    return try LayoutWritten(changed: true, version: version(saved), fieldsChanged: changed,
                        detail: (restored.map { "Restored layout version \($0) as version \(saved.layoutVersion). " }
                            ?? "The layout is version \(saved.layoutVersion) now. ")
                            + "The window shows it now.").answer(status: "updated", ["_before": .string(currentVersion)])
                }
            } catch {
                let failure = error as? ToolFailureError
                let call = failure?.nextCall.flatMap { try? JSONValue.parse(Data($0.utf8)) }
                    ?? .object(["tool": .string("app"), "input": .object(["action": .string("layout.read")])])
                return .object(["status": .string(failure?.status.rawValue ?? "failed"),
                    "reason": .string(failure?.code ?? "layout_write_failed"),
                    "detail": .string(failure?.message ?? "\(file.path) could not be written: \(error.localizedDescription)."),
                    "effects": .string(failure?.effects.rawValue ?? "unknown"),
                    "remedy": Repair.reconcile(instruction: failure?.instruction
                        ?? "Read the layout and backup before another write; fix the reported storage error.", nextCall: call)])
            }
        }
    }

    @discardableResult
    public static func setExpanded(_ open: Bool, surface: String, block: String, dataRoot: URL) -> Result<SurfaceLayout, SurfaceLayoutFailure> {
        withLoaded(dataRoot) { state in
            let file = file(state.root)
            do {
                let saved = try CredentialFileLock.withLock(file) {
                    refresh(&state)
                    var next = try state.availability.get()
                    guard var blocks = next.surfaces[surface],
                          let index = blocks.firstIndex(where: { $0.name == block }), blocks[index].expanded != nil else {
                        throw JSONValue.ShapeError(description: "\(surface).\(block) is not a foldable layout block")
                    }
                    guard blocks[index].expanded != open else { return next }
                    blocks[index].expanded = open
                    next.surfaces[surface] = blocks
                    return try commit(next, over: &state, source: "person")
                }
                return .success(saved)
            } catch { return .failure(storageFailure(file, error)) }
        }
    }

    private static func commit(_ next: SurfaceLayout, over state: inout Loaded, source: String) throws -> SurfaceLayout {
        var saved = next
        let current = try state.availability.get()
        let (version, overflow) = current.layoutVersion.addingReportingOverflow(1)
        guard !overflow else {
            throw ToolFailureError("The layout version is exhausted. No write was attempted; the saved layout is preserved.",
                effects: .none, code: "layout_version_exhausted",
                instruction: "Repair the layout version while preserving its original bytes before changing the layout.", recovery: .reconcile)
        }
        saved.layoutVersion = version
        saved.seededFrom = current.seededFrom
        saved.updatedAt = NativeTimestampFormat.plainZulu(Date())
        saved.source = source
        saved.digest = try content(saved).digest
        let file = file(state.root)
        let replaced: Data
        do { replaced = try Data(contentsOf: file) }
        catch {
            throw ToolFailureError("Cannot read \(file.path) for its backup: \(error.localizedDescription). No write was attempted.",
                effects: .none, nextCall: ToolFailureError.call("app", ["action": .string("layout.read")]),
                code: "layout_backup_read_failed", instruction: "Restore read access to the layout before changing it.", recovery: .reconcile)
        }
        let backup = previous(state.root)
        do { try DurableFiles.writeDataAtomicDurable(replaced, to: backup) }
        catch {
            throw ToolFailureError(
                "Backup write failed at \(backup.path): \(error.localizedDescription). The backup may have changed; layout replacement was not attempted.",
                effects: .unknown, nextCall: ToolFailureError.call("app", ["action": .string("layout.read")]),
                code: "layout_backup_write_failed", instruction: "Inspect the backup and fix the reported storage error before another write.",
                    recovery: .reconcile)
        }
        do { try write(saved, to: file) }
        catch {
            throw ToolFailureError("""
                The previous layout was saved at \(backup.path); replacing \(file.path) failed: \(error.localizedDescription). The on-disk layout is \
                unverified.
                """,
                effects: .partial, nextCall: ToolFailureError.call("app", ["action": .string("layout.read")]),
                code: "layout_replacement_failed", instruction: "Read the layout and backup before another change; fix the reported storage error.",
                    recovery: .reconcile)
        }
        state.availability = .available(saved)
        state.stamp = nil
        return saved
    }

    private static func refused(_ reason: String, _ detail: String,
                                instruction: String = "Read the current layout and its shape; correct the requested change.",
                                next: JSONValue = .object(["tool": .string("app"), "input": .object(["action": .string("layout.read")])])) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string(reason), "changed": .bool(false), "effects": .string("none"), "detail": .string(detail),
            "remedy": .object(["kind": .string("correct_arguments"), "instruction": .string(instruction), "next_call": next])])
    }

    static func undoState(_ root: URL, _ step: UndoStep) throws -> UndoState {
        let live = try validated(file: file(root))
        if try content(live).digest == step.before.split(separator: "@").last.map(String.init) { return .back(nil) }
        guard try version(live) == step.after else { return .unavailable("The layout changed again.") }
        guard let prior = try? validated(file: previous(root)), try version(prior) == step.before else {
            return .unavailable("I no longer have that layout.")
        }
        return .ready(["layout": try JSONValue.fromEncodable(prior), "layout_version": .string(step.after)])
    }

    private static func ownPages(dataRoot: URL) throws -> Set<String> {
        do { return Set(try AbilityStore(dataRoot: dataRoot).pageParts().map(\.page)) }
        catch {
            throw ToolFailureError("The abilities could not be read to check which pages are the agent's own: \(error.localizedDescription). "
                + "Nothing was written.", effects: .none, nextCall: ToolFailureError.call("app", ["page": .string("tools")]),
                code: "abilities_unreadable", instruction: "Repair the reported ability-store problem, then place the page again.", recovery: .inspect)
        }
    }

    private static func storageFailure(_ file: URL, _ error: Error) -> SurfaceLayoutFailure {
        SurfaceLayoutFailure(path: file.path, detail: "Layout unavailable: \(error.localizedDescription).",
            instruction: ToolFailureError.fileRepairInstruction(file,
                    shape: "The file must be a valid SurfaceLayout JSON object; use layout.read's blocks and profiles as the vocabulary.")
                    + " Repair the saved layout while preserving its original bytes; layout.write is blocked until it validates.")
    }

    public static func failureResult(_ failure: SurfaceLayoutFailure) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string("invalid_file"), "effects": .string("none"),
            "path": .string(failure.path), "detail": .string(failure.localizedDescription),
            "blocks": .object(blockVocabulary.mapValues(JSONValue.string)), "profiles": .string(SurfaceLayout.profilesAbout),
            "remedy": Repair.remedy(owner: failure.path, nextCall: nil, tap: nil, instruction: failure.instruction)])
    }

    private static var blockVocabulary: [String: String] {
        Dictionary(uniqueKeysWithValues: SurfaceLayout.vocabulary.map { surface, about, blocks in
            (surface, about + ". Blocks: " + blocks.map { $0.shows.isEmpty ? $0.name : "\($0.name) (\($0.shows))" }.joined(separator: ", ")
                + (SurfaceLayout.pageSurfaces.contains(surface) ? ". " + SurfaceLayout.pageBlockAbout : ""))
        })
    }

    private static func validated(_ document: JSONValue) throws -> SurfaceLayout {
        var layout = try document.decodedExactly(as: SurfaceLayout.self)
        guard layout.layoutVersion > 0 else {
            throw JSONValue.ShapeError(description: "layoutVersion must be a positive integer")
        }
        let known = Dictionary(uniqueKeysWithValues: SurfaceLayout.vocabulary.map { ($0.surface, $0.blocks.map(\.name)) })
        func shape(_ text: String) -> JSONValue.ShapeError { JSONValue.ShapeError(description: text) }
        for (surface, blocks) in layout.surfaces.sorted(by: { $0.key < $1.key }) {
            guard let names = known[surface] else {
                throw shape("surfaces.\(surface) is not a surface; they are \(known.keys.sorted().joined(separator: ", "))")
            }
            var seen = Set<String>()
            for (index, block) in blocks.enumerated() {
                let at = "surfaces.\(surface)[\(index)]"
                guard names.contains(block.name) || SurfaceLayout.ownPage(surface, block.name) != nil else {
                    let takesPages = SurfaceLayout.pageSurfaces.contains(surface)
                    if takesPages, block.name.hasPrefix(SurfaceLayout.pagePrefix),
                       let refusal = AppDoorNames.ownPageRefusal(String(block.name.dropFirst(SurfaceLayout.pagePrefix.count))) {
                        throw shape("\(at).name \"\(block.name)\": \(refusal)")
                    }
                    throw shape("\(at).name \"\(block.name)\" is not a \(surface) block; they are \(names.joined(separator: ", "))"
                        + (takesPages ? ", or page:<id> for a page of the agent's own" : ""))
                }
                guard seen.insert(block.name).inserted else { throw shape("\(at).name \"\(block.name)\" is listed twice") }
                let folds = SurfaceLayout.folds.contains(surface + "." + block.name)
                guard (block.expanded != nil) == folds else {
                    throw shape(folds ? "\(at).expanded is missing"
                        : "\(at).expanded is only on a block that folds: \(SurfaceLayout.folds.sorted().joined(separator: ", "))")
                }
            }
        }
        let profiles = SurfaceLayout.seed(from: "", at: "").profiles.keys
        let blocks = Set(known.flatMap { surface, names in names.map { surface + "." + $0 } })
        for (name, profile) in layout.profiles.sorted(by: { $0.key < $1.key }) {
            guard profiles.contains(name) else { throw shape("profiles.\(name) is not a profile; they are \(profiles.sorted().joined(separator: ", "))") }
            for (index, hidden) in profile.hidden.enumerated() where !blocks.contains(hidden) && !SurfaceLayout.placesOwnPage(hidden) {
                throw shape("profiles.\(name).hidden[\(index)] \"\(hidden)\" names no surface.block")
            }
        }
        guard profiles.contains(layout.phone) else { throw shape("phone \"\(layout.phone)\" is not a profile") }
        layout.addMissing()
        return layout
    }

    private static func validated(file: URL) throws -> SurfaceLayout {
        var saved = try readDocument(file).decodedExactly(as: SurfaceLayout.self)
        saved.dropRemoved()
        return try validated(JSONValue.fromEncodable(saved))
    }

    private static func readDocument(_ file: URL) throws -> JSONValue {
        let document = try JSONValue.parse(Data(contentsOf: file))
        guard case .object(var fields) = document, fields["source"] == .string("her") else { return document }
        fields["source"] = .string("agent")
        return .object(fields)
    }

    private static func content(_ layout: SurfaceLayout) throws -> JSONValue {
        var bare = layout
        (bare.layoutVersion, bare.seededFrom, bare.updatedAt, bare.source, bare.digest) = (0, "", "", "", "")
        return try JSONValue.fromEncodable(bare)
    }

    private static func version(_ layout: SurfaceLayout) throws -> String { try "\(layout.layoutVersion)@" + content(layout).digest }

    private static func withLoaded<T: Sendable>(_ root: URL, _ body: @Sendable (inout Loaded) -> T) -> T {
        let key = root.standardizedFileURL.path
        return loaded.withLock { states in
            var current = states[key] ?? scan(root)
            refresh(&current)
            defer { states[key] = current }
            return body(&current)
        }
    }

    public static func file(_ root: URL) -> URL { root.appendingPathComponent(SurfaceLayout.path) }

    private static func previous(_ root: URL) -> URL { root.appendingPathComponent("ui/layout.previous.json") }

    private static func refresh(_ state: inout Loaded) {
        let file = file(state.root)
        let now = SnapshotTailOpLog.fileStamp(file)
        guard now == nil || now != state.stamp || state.availability.failure != nil else { return }
        state.stamp = now
        do {
            state.availability = .available(try validated(file: file))
        } catch {
            state.availability = .unavailable(storageFailure(file, error))
        }
    }

    private static func scan(_ root: URL) -> Loaded {
        let build = NativeAgentBuildIdentity.current
        let file = file(root)
        do {
            try seed(file, from: "\(build.version) (\(build.build))")
            let identity = SnapshotTailOpLog.fileStamp(file)
            return Loaded(root: root, availability: .available(try validated(file: file)), stamp: identity)
        } catch {
            return Loaded(root: root, availability: .unavailable(storageFailure(file, error)), stamp: nil)
        }
    }

    private static func seed(_ file: URL, from build: String) throws {
        let helpersOff = UserDefaults.standard.object(forKey: "uiBotsShelfPreview") as? Bool == false
        var fresh = SurfaceLayout.seed(from: build, at: NativeTimestampFormat.plainZulu(Date()), hidden: helpersOff ? ["rail.bots"] : [])
        fresh.digest = try content(fresh).digest
        try CredentialFileLock.withLock(file) {
            guard let identity = entryStamp(file) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            if identity != .absent {
                let saved = try readDocument(file).decodedExactly(as: SurfaceLayout.self)
                guard saved.layoutVersion == 1, saved.source == "seed",
                      saved.digest == (try content(saved).digest), saved.digest != fresh.digest else { return }
            }
            try write(fresh, to: file)
        }
    }

    private static func write(_ layout: SurfaceLayout, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(layout), to: file)
    }

    private static func entryStamp(_ file: URL) -> SnapshotTailOpLog.FileStamp? {
        var info = stat()
        guard unsafe lstat(file.path, &info) == 0 else { return errno == ENOENT ? .absent : nil }
        return SnapshotTailOpLog.FileStamp(info)
    }
}
