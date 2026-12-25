import Synchronization
import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import os
// Blueprint: | `AgentRecipeStore.swift` | `AgentRecipeStore`, `Resources/agent-hosts.json`, `Resources/grok-routine.json`, `AgentHostDirectory.rows`, `AgentHostRow.A2A`, `recipe(for:)`, `load`, `recipe`, `launch`, `read`, `write`, `learn`; dry-run mode belongs to the explicit conversation operation; the catalog stands only while its folder and every recipe file have the stamps they were read at |

public enum AgentRecipeStore {
    static let recipeVersions = 1...(Int.max - 1)

    public struct Recipe: Codable, Sendable, Equatable {
        public var recipeVersion: Int
        public var seededFrom: String
        public var updatedAt: String
        public var source: String
        public var digest: String
        public var host: AgentHostRow
        public var seedHost: AgentHostRow? = nil
        public var authoredFields: [String]? = nil

        public var hostDigest: String { get throws { try JSONValue.fromEncodable(host).digest } }
    }

    public struct Snapshot: Sendable {
        let reading = UUID()
        public let recipes: [Recipe]
        public let rows: [AgentHostRow]
        public let hosts: [AgentHostRow]
        public let recipesByID: [String: Recipe]
        public let hostsByID: [String: AgentHostRow]

        public func recipe(_ id: String) -> Recipe? { recipesByID[id] }

        public func host(named name: String) -> AgentHostRow? {
            hostsByID[name] ?? AgentHostDirectory.named(name, in: hosts) { $0 }
        }
    }

    private struct Loaded: Sendable {
        let root: URL
        let problems: [String: String]
        let snapshot: Snapshot
        let files: [String: SnapshotTailOpLog.FileStamp?]
        var stands: Bool { files.allSatisfy { $1 != nil && SnapshotTailOpLog.fileStamp(path: $0) == $1 } }

        init(root: URL, recipes: [Recipe], problems: [String: String], files: [String: SnapshotTailOpLog.FileStamp?]) {
            self.root = root
            self.files = files
            self.problems = problems
            let rows = recipes.map(\.host)
            let hosts = rows.filter { $0.route != .a2a }
            let recipesByID = Dictionary(recipes.map { ($0.host.id, $0) }, uniquingKeysWith: { first, _ in first })
            let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.snapshot = Snapshot(recipes: recipes, rows: rows, hosts: hosts, recipesByID: recipesByID, hostsByID: hostsByID)
        }
    }

    private static let catalog = Mutex<Loaded?>(nil)

    public static func snapshot(dataRoot: URL? = nil) -> Snapshot { readLoaded(dataRoot: dataRoot).snapshot }

    public static var recipes: [Recipe] { snapshot().recipes }

    public static var rows: [AgentHostRow] { snapshot().rows }

    public static func requireAvailable() throws {
        let state = readLoaded()
        guard let failure = state.problems["catalog"] else { return }
        throw ToolFailureError(failure, effects: .none, owner: folder(state.root).path,
            nextCall: ToolFailureError.call("app", ["action": .string("agent.recipe")]),
            code: "agent_recipe_catalog_unavailable",
            instruction: "Repair the named source, then read the recipe catalog again.")
    }

    public static func recipe(_ id: String) -> Recipe? { snapshot().recipe(id) }

    public static func grokRoutine(dataRoot: URL) throws -> AgentHostRow.GrokRoutine {
        let state = readLoaded(dataRoot: dataRoot)
        guard state.root.standardizedFileURL == dataRoot.standardizedFileURL else {
            throw ShapeError(description: "The loaded agent recipes belong to a different data root")
        }
        if let failure = state.problems["catalog"] ?? state.problems["grok-bot"] { throw ShapeError(description: failure) }
        guard let routine = state.snapshot.recipesByID["grok-bot"]?.host.grokRoutine else {
            throw ShapeError(description: "host.grokRoutine is missing from agents/recipes/grok-bot.json")
        }
        return routine
    }

    public static func recipe(for peer: AgentPeerContact) throws -> Recipe {
        try withLoaded { state -> Result<Recipe, ShapeError> in
            if let failure = state.problems["catalog"] { return .failure(ShapeError(description: failure)) }
            let file = folder(state.root).appendingPathComponent(peer.id + ".json")
            if FileManager.default.fileExists(atPath: file.path) {
                if let known = state.snapshot.recipe(peer.id) { return .success(known) }
            } else {
                let build = NativeAgentBuildIdentity.current
                seed(AgentHostDirectory.seed(peer), in: folder(state.root), from: "\(build.version) (\(build.build))")
                guard FileManager.default.fileExists(atPath: file.path) else {
                    return .failure(ShapeError(description: "agents/recipes/\(peer.id).json is missing and could not be written"))
                }
            }
            do {
                let recipe = try validated(file: file)
                guard recipe.host.id == peer.id else { throw ShapeError(description: "host.id is not \(peer.id)") }
                return .success(recipe)
            } catch { return .failure(ShapeError(description: "agents/recipes/\(peer.id).json doesn't read as a recipe: \(error)")) }
        }.get()
    }

    public static func launch(_ id: String, dataRoot: URL) throws -> AgentHostLaunches.Launch {
        guard validID(id) else { throw ShapeError(description: "Invalid host recipe identity.") }
        let file = folder(dataRoot).appendingPathComponent(id + ".json")
        return try CredentialFileLock.withLock(file) {
            let recipe: Recipe
            do { recipe = try validated(file: file) }
            catch { throw ShapeError(description: "\(file.path) could not be read as the addressed host recipe: \(error.localizedDescription)") }
            guard recipe.host.id == id else { throw ShapeError(description: "host.id is not \(id) in \(file.path)") }
            return (recipe.host.acp, recipe.host.commandLine)
        }
    }

    public static func load(dataRoot: URL) {
        var peers: [AgentPeerContact] = []
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list().filter { $0.transport == .a2a } }
        catch { nativeLog("AgentRecipeStore: the saved contacts' own recipes were not installed: %@", error.localizedDescription) }
        catalog.withLock { $0 = scan(dataRoot, a2a: peers) }
    }

    public static func read(host: String?) throws -> JSONValue {
        let state = readLoaded()
        let folder = folder(state.root)
        if let failure = state.problems["catalog"] {
            return .object(["status": .string("unavailable"), "detail": .string(failure),
                "stale": .bool(!state.snapshot.recipes.isEmpty), "folder": .string(folder.path),
                "problems": .object(state.problems.mapValues(JSONValue.string))])
        }
        guard let host else {
            return try RecipeRead(recipes: state.snapshot.recipes.map { recipe in
                RecipeEntry(host: recipe.host.id, recipeVersion: recipe.recipeVersion, name: recipe.host.displayName,
                            route: recipe.host.route.rawValue, source: recipe.source)
            }, problems: state.problems.isEmpty ? nil : state.problems, folder: folder.path).answer(status: "ok")
        }
        guard let recipe = AgentHostDirectory.named(host, in: state.snapshot.recipes, \.host) else { return unknown(host, state) }
        return try RecipeRead(host: recipe.host.id, recipe: JSONValue.fromEncodable(recipe),
            previous: try? JSONValue.parse(Data(contentsOf: folder.appendingPathComponent(recipe.host.id + ".previous.json"))),
            path: folder.appendingPathComponent(recipe.host.id + ".json").path).answer(status: "ok")
    }

    private static func stamp(_ recipe: Recipe) throws -> String {
        try "\(recipe.recipeVersion)@" + recipe.hostDigest
    }

    static func undoState(_ root: URL, _ step: UndoStep) throws -> UndoState {
        let id = step.subject
        guard validID(id) else { return .unavailable("I no longer have that recipe.") }
        let live = try validated(file: folder(root).appendingPathComponent(id + ".json"))
        if try live.hostDigest == step.before.split(separator: "@").last.map(String.init) { return .back(nil) }
        guard live.host.id == id, try stamp(live) == step.after else { return .unavailable("The recipe changed again.") }
        guard let prior = try? validated(file: folder(root).appendingPathComponent(id + ".previous.json")),
              prior.host.id == id, try stamp(prior) == step.before else { return .unavailable("I no longer have that recipe.") }
        return .ready(["host": .string(id), "recipe": try JSONValue.fromEncodable(prior)])
    }

    public static func write(host: String, document: JSONValue, undoing receipt: JSONValue? = nil) -> JSONValue {
        let given: Recipe
        do { given = try validated(document) }
        catch { return refused("invalid_recipe",
            "recipe doesn't match a recipe's shape: \(error). Start from agent.recipe's recipe and change only what you mean to.") }
        return withLoaded { state in
            let id = AgentHostDirectory.named(host, in: state.snapshot.recipes, \.host)?.host.id ?? host
            guard let current = state.snapshot.recipe(id) else {
                guard receipt == nil, validID(id), given.host.id == id else { return unknown(host, state) }
                let file = folder(state.root).appendingPathComponent(id + ".json")
                do { return try CredentialFileLock.withLock(file) {
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
                        return refused("existing_recipe", "\(file.path) is a symbolic link. Replace it with a regular file before writing its recipe.")
                    }
                    if FileManager.default.fileExists(atPath: file.path) {
                        let previous = folder(state.root).appendingPathComponent(id + ".previous.json")
                        try? FileManager.default.removeItem(at: previous)
                        try FileManager.default.moveItem(at: file, to: previous)
                    }
                    var saved = given
                    saved.recipeVersion = 1
                    saved.source = "written"
                    saved.updatedAt = NativeTimestampFormat.plainZulu(Date())
                    saved.digest = try saved.hostDigest
                    try write(saved, to: file)
                    return try RecipeEntry(host: id, recipeVersion: 1, changed: true, hostDigest: saved.hostDigest, path: file.path,
                        undoUnavailable: "This new recipe has no previous version; its file is \(file.path).").answer(status: "written")
                } } catch { return writeFailed(file: file, previous: nil, error: error) }
            }
            let file = folder(state.root).appendingPathComponent(id + ".json")
            let previous = folder(state.root).appendingPathComponent(id + ".previous.json")
            do {
                return try CredentialFileLock.withLock(file) {
                    let onDisk = try validated(file: file)
                    guard onDisk == current else {
                        return refused("stale_recipe", "\(file.path) changed since this app read it; read it again.")
                    }
                    var saved = current
                    let before = try stamp(saved)
                    if let held = receipt?.objectValue {
                        guard held["host"] == .string(id), held["version"] == .string(before) else {
                            return refused("stale_recipe", "The recipe changed after that receipt.")
                        }
                        guard let prior = try? validated(file: previous), prior == given, held["before"] == .string(try stamp(prior)) else {
                            return refused("undo_unavailable", "I no longer have that recipe.")
                        }
                    }
                    guard given.host.id == saved.host.id else { return refused("invalid_recipe", "host.id stays \(saved.host.id).") }
                    let restored = (try? validated(file: previous)).flatMap { $0.host == given.host ? $0.recipeVersion : nil }
                    guard restored != nil || given.recipeVersion == saved.recipeVersion else {
                        return refused("stale_recipe", """
                            That recipe was read at version \(given.recipeVersion); it is at \(saved.recipeVersion) now. Read it again with \
                            agent.recipe.
                            """)
                    }
                    let changed = JSONValue.differences((try? JSONValue.fromEncodable(saved.host)) ?? .null, (try? JSONValue.fromEncodable(
                        given.host)) ?? .null)
                    guard !changed.isEmpty else {
                        return try RecipeEntry(host: id, recipeVersion: saved.recipeVersion, detail: "That is the recipe as it is. Nothing was written.",
                                               changed: false).answer(status: "unchanged")
                    }
                    try commit(&saved, host: given.host, source: "written", file: file, previous: previous)
                    guard try stamp(validated(file: file)) == stamp(saved) else {
                        throw ShapeError(description: "I couldn't confirm the saved recipe.")
                    }
                    return try RecipeEntry(host: id, recipeVersion: saved.recipeVersion,
                        detail: (restored.map { "Restored \(saved.host.displayName)'s recipe version \($0) as version \(saved.recipeVersion). " }
                            ?? "\(saved.host.displayName)'s recipe is version \(saved.recipeVersion) now. ")
                            + """
                                A contact reached by it reads Unverified since the recipe changed until its \
                                next message proves it.
                                """, changed: true, fieldsChanged: changed, restoredVersion: restored, hostDigest: saved.hostDigest,
                        path: file.path, previousPath: previous.path).answer(status: "written", ["_before": .string(before)])
                }
            } catch { return writeFailed(file: file, previous: previous, error: error) }
        }
    }

    public static func learn(_ started: Recipe, host: AgentHostRow) throws -> Recipe {
        try withLoaded { state -> Result<Recipe, ShapeError> in
            let file = folder(state.root).appendingPathComponent(started.host.id + ".json")
            let previous = folder(state.root).appendingPathComponent(started.host.id + ".previous.json")
            let moved = ShapeError(description: "\(file.path) changed since the dry run read it; read it again with agent.recipe")
            guard state.snapshot.recipe(started.host.id) == started else { return .failure(moved) }
            do {
                return try CredentialFileLock.withLock(file) {
                    guard try validated(file: file) == started else { return .failure(moved) }
                    var saved = started
                    try commit(&saved, host: host, source: "learned", file: file, previous: previous)
                    return .success(saved)
                }
            } catch { return .failure(ShapeError(description: """
                Recipe save failed: \(error.localizedDescription). \(file.path) or \(previous.path) may have changed; inspect both files on disk \
                before another write.
                """)) }
        }.get()
    }

    private static func commit(_ saved: inout Recipe, host: AgentHostRow, source: String, file: URL, previous: URL) throws {
        let next = saved.recipeVersion.addingReportingOverflow(1)
        guard recipeVersions.contains(saved.recipeVersion), !next.overflow, recipeVersions.contains(next.partialValue) else {
            throw ShapeError(description: "Recipe version cannot be incremented; preserve and repair \(file.path) before writing")
        }
        if source != "re-seeded" {
            saved.authoredFields = Array(Set(saved.authoredFields ?? []).union(JSONValue.differences(
                try JSONValue.fromEncodable(saved.host), try JSONValue.fromEncodable(host)))).sorted()
        }
        saved.host = host
        saved.recipeVersion = next.partialValue
        saved.updatedAt = NativeTimestampFormat.plainZulu(Date())
        saved.source = source
        saved.digest = try saved.hostDigest
        try DurableFiles.writeDataAtomicDurable(Data(contentsOf: file), to: previous)
        try write(saved, to: file)
    }

    private static func refused(_ reason: String, _ detail: String) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string(reason), "changed": .bool(false), "effects": .string("none"),
                 "detail": .string(detail + " Nothing was written.")])
    }

    private static func writeFailed(file: URL, previous: URL?, error: Error) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string("write_failed"), "changed": .null,
            "effects": .string("unknown"), "path": .string(file.path), "previous": previous.map { .string($0.path) } ?? .null,
            "detail": .string("""
                Recipe save failed: \(error.localizedDescription). The recipe\(previous == nil ? "" : " or its previous-version backup") may have \
                changed.
                """),
            "remedy": Repair.reconcile(instruction: """
                Inspect the recipe and any previous-version file on disk before another write; ask the user to resolve the reported storage \
                failure, preserving every version.
                """,
                nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
                    "args": .object(["path": .string(file.path)])])]))])
    }

    private static func unknown(_ host: String, _ state: Loaded) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string("unknown_host"), "changed": .bool(false),
                 "detail": .string(state.problems[AgentHostDirectory.normalize(host)] ?? "No recipe for \(host). agent.recipe with no host lists them.")])
    }

    private static func validated(_ document: JSONValue) throws -> Recipe {
        try document.validate(schema: writeArgumentSchema)
        let recipe = try document.decodedExactly(as: Recipe.self)
        guard recipeVersions.contains(recipe.recipeVersion) else {
            throw ShapeError(description: "recipeVersion must be in \(recipeVersions); existing bytes were preserved")
        }
        if try shippedHosts.get().contains(where: { $0.id == recipe.host.id }),
           recipe.seedHost == nil || recipe.authoredFields == nil {
            throw ShapeError(
                description: "Seeded hosts require explicit seedHost and authoredFields; preserve and repair missing provenance from retained evidence")
        }
        _ = try recipe.hostDigest
        return recipe
    }

    private typealias ShapeError = JSONValue.ShapeError

    private static func validated(file: URL) throws -> Recipe {
        let document = try JSONValue.parse(Data(contentsOf: file))
        return try validated(document)
    }

    private static func readLoaded(dataRoot: URL? = nil) -> Loaded { withLoaded(dataRoot: dataRoot) { $0 } }

    private static func withLoaded<T: Sendable>(dataRoot: URL? = nil, _ body: @Sendable (Loaded) -> T) -> T {
        catalog.withLock { catalog in
            if let read = catalog, read.stands { return body(read) }
            let root = catalog?.root ?? dataRoot ?? PersistenceCore.defaultDataRoot()
            let current = scan(root, seedMissing: catalog == nil)
            catalog = current
            return body(current)
        }
    }

    private static func folder(_ root: URL) -> URL { root.appendingPathComponent("agents/recipes", isDirectory: true) }

    private static let shippedHosts = Result<[AgentHostRow], Error> {
        guard let file = Bundle.module.url(forResource: "agent-hosts", withExtension: "json") else {
            throw ShapeError(
                description: "The bundled agent-hosts.json seed is missing; tell the user this copy of NativeAgent is missing its agent host recipes")
        }
        return try JSONValue.parse(Data(contentsOf: file)).decodedExactly(as: [AgentHostRow].self)
    }

    private static let shippedSeeds: (hosts: [AgentHostRow], problems: [String: String]) = {
        var hosts: [AgentHostRow]
        do { hosts = try shippedHosts.get() }
        catch { return ([], ["catalog": "The shipped agent host recipes could not be read: \(error). Reinstall NativeAgent; no recipe was read or seeded."]) }
        do {
            guard let file = Bundle.module.url(forResource: "grok-routine", withExtension: "json") else {
                throw ShapeError(
                    description: "The bundled grok-routine.json seed is missing; tell the user this copy of NativeAgent is missing its Grok navigation seed")
            }
            let routine = try JSONValue.parse(Data(contentsOf: file)).decodedExactly(as: AgentHostRow.GrokRoutine.self)
            if let index = hosts.firstIndex(where: { $0.id == "grok-bot" }) { hosts[index].grokRoutine = routine }
            return (hosts, [:])
        } catch {
            hosts.removeAll { $0.id == "grok-bot" }
            return (hosts, ["grok-bot": "Grok Bot's navigation seed could not be read: \(error.localizedDescription)"])
        }
    }()

    private static func scan(_ root: URL, a2a peers: [AgentPeerContact] = [], seedMissing: Bool = true) -> Loaded {
        let folder = folder(root), shipped = shippedSeeds
        if shipped.problems["catalog"] != nil { return Loaded(root: root, recipes: [], problems: shipped.problems, files: [:]) }
        let order = shipped.hosts.map(\.id), build = NativeAgentBuildIdentity.current
        let hosts = shipped.hosts + peers.map(AgentHostDirectory.seed)
        var unseeded: [String: String] = [:]
        if seedMissing {
            for host in hosts { unseeded[host.id] = seed(host, in: folder, from: "\(build.version) (\(build.build))") }
        }
        var recipes: [Recipe] = [], problems = shipped.problems
        var files = [folder.path: SnapshotTailOpLog.fileStamp(folder)]
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch {
            let words = "Agent recipe catalog could not be enumerated at \(folder.path): \(error.localizedDescription). Repair access and reload the catalog."
            problems["catalog"] = words
            return Loaded(root: root, recipes: [], problems: problems, files: files)
        }
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard validID(id) else { continue }
            let path = folder.appendingPathComponent(name)
            files[path.path] = .some(SnapshotTailOpLog.fileStamp(path))
            let why: String
            do {
                let recipe = try CredentialFileLock.withLock(path) { try validated(file: path) }
                if recipe.host.id == id { recipes.append(recipe); continue }
                why = "host.id is not \(id)"
            } catch { why = "\(error)" }
            problems[id] = "agents/recipes/\(name) doesn't read as a recipe: \(why). Write its whole recipe with "
                + "agent.recipe_write, which keeps this file as \(id).previous.json; until then this app doesn't know \(id)."
        }
        for id in Set(order).union(unseeded.keys) where problems[id] == nil && !recipes.contains(where: { $0.host.id == id }) {
            problems[id] = unseeded[id] ?? "agents/recipes/\(id).json is missing, so this app doesn't know \(id). The app installs it again when it next starts."
        }
        recipes.sort { (order.firstIndex(of: $0.host.id) ?? order.count, $0.host.id) < (order.firstIndex(of: $1.host.id) ?? order.count, $1.host.id) }
        return Loaded(root: root, recipes: recipes, problems: problems, files: files)
    }

    @discardableResult
    private static func seed(_ host: AgentHostRow, in folder: URL, from build: String) -> String? {
        let file = folder.appendingPathComponent(host.id + ".json")
        var fresh = Recipe(recipeVersion: 1, seededFrom: build, updatedAt: NativeTimestampFormat.plainZulu(Date()),
                source: "seeded", digest: "", host: host, seedHost: host, authoredFields: [])
        do {
            fresh.digest = try fresh.hostDigest
            try CredentialFileLock.withLock(file) {
                if FileManager.default.fileExists(atPath: file.path) {
                    var saved = try validated(file: file)
                    let previous = folder.appendingPathComponent(host.id + ".previous.json")
                    guard let baseline = saved.seedHost, let authoredFields = saved.authoredFields else {
                        throw ShapeError(description: """
                            Seed provenance (seedHost and authoredFields) is missing; preserve this authored recipe and repair its provenance from \
                            retained evidence before seed merging
                            """)
                    }
                    let before = try JSONValue.fromEncodable(saved.host)
                    let authored = Set(authoredFields).union(JSONValue.differences(try JSONValue.fromEncodable(baseline), before))
                    let merged = try merging(before, seed: JSONValue.fromEncodable(host), authored: authored).decodedExactly(as: AgentHostRow.self)
                    guard saved.seedHost != host || saved.authoredFields != authored.sorted() || saved.host != merged else { return }
                    saved.seedHost = host
                    saved.seededFrom = build
                    saved.authoredFields = authored.sorted()
                    if saved.host != merged {
                        try commit(&saved, host: merged, source: "re-seeded", file: file, previous: previous)
                    } else { try write(saved, to: file) }
                    return
                }
                try write(fresh, to: file)
            }
            return nil
        } catch {
            let words = "\(file.path) could not be seeded: \(error.localizedDescription)"
            nativeLog("AgentRecipeStore: %@", words)
            return words
        }
    }

    private static func merging(_ current: JSONValue, seed: JSONValue, authored: Set<String>, path: String = "") -> JSONValue {
        if authored.contains(path) { return current }
        guard case .object(let before) = current, case .object(let after) = seed else {
            return authored.contains(where: { $0.hasPrefix(path + ".") }) ? current : seed
        }
        return .object(Dictionary(uniqueKeysWithValues: Set(before.keys).union(after.keys).compactMap { key in
            let value = merging(before[key] ?? .null, seed: after[key] ?? .null, authored: authored,
                path: path.isEmpty ? key : path + "." + key)
            return value == .null ? nil : (key, value)
        }))
    }

    static func faults(dataRoot: URL) -> [Fault] {
        guard catalog.withLock({ $0?.root.standardizedFileURL == dataRoot.standardizedFileURL }) else { return [] }
        return readLoaded().problems.sorted { $0.key < $1.key }.map { id, words in
            let file = id == "catalog" ? folder(dataRoot) : folder(dataRoot).appendingPathComponent(id + ".json")
            let known = shippedSeeds.hosts.first { $0.id == id }
            let since = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return Fault(id: "agent.recipe:" + id, title: id == "catalog" ? "Agent recipes" : (known?.displayName ?? id) + "'s recipe",
                words: words, since: since,
                remedy: Repair.remedy(owner: file.path, nextCall: call(known, file: file), tap: nil), page: "page:agents",
                steeredBy: since == nil ? [] : nil)
        }
    }

    private static func call(_ host: AgentHostRow?, file: URL) -> JSONValue {
        if let host {
            var seeded = Recipe(recipeVersion: 1, seededFrom: "seed", updatedAt: "", source: "seeded", digest: "", host: host, seedHost: host,
                authoredFields: [])
            do {
                seeded.digest = try seeded.hostDigest
                return .object(["tool": .string("app"), "input": .object(["action": .string("agent.recipe_write"),
                    "args": .object(["host": .string(host.id), "recipe": try JSONValue.fromEncodable(seeded)])])])
            } catch { nativeLog("AgentRecipeStore: %@ has no valid seed identity: %@", host.id, error.localizedDescription) }
        }
        return .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
            "args": .object(["path": .string(file.path)])])])
    }

    private static func write(_ recipe: Recipe, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(recipe), to: file)
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}
