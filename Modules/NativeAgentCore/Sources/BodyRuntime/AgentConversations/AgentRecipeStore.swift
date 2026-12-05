import Synchronization
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `AgentRecipeStore.swift` | `AgentRecipeStore`, `Resources/agent-hosts.json`, `Resources/grok-routine.json`, `AgentHostDirectory.rows`, `AgentHostRow.A2A`, `recipe(for:)`, `load`, `recipe`, `launch`, `read`, `write`, `learn`; dry-run mode belongs to the explicit conversation operation |

/// Saved recipes own every connect, send and health read; the shipped recipe files only seed them. Reseeding may update only seed-owned fields; authored
/// values survive, including hosts absent from the shipped recipes.
public enum AgentRecipeStore {
    public struct Recipe: Codable, Sendable, Equatable {
        /// Hand edits need not bump versions, so versions alone cannot prove identity.
        public var recipeVersion: Int
        public var seededFrom: String
        public var updatedAt: String
        public var source: String
        /// The last app-written digest detects unversioned hand edits.
        public var digest: String
        public var host: AgentHostRow
        public var seedHost: AgentHostRow? = nil
        public var authoredFields: [String]? = nil

        /// Round-trip proof must capture recipe identity so later edits invalidate it.
        public var hostDigest: String { get throws { try JSONValue.fromEncodable(host).digest } }
    }

    public struct Snapshot: Sendable {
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
        var root: URL
        var recipes: [Recipe]
        var problems: [String: String]
        var snapshot: Snapshot

        init(root: URL, recipes: [Recipe], problems: [String: String]) {
            self.root = root
            self.recipes = recipes
            self.problems = problems
            let rows = recipes.map(\.host)
            let hosts = rows.filter { $0.route != .a2a }
            let recipesByID = Dictionary(recipes.map { ($0.host.id, $0) }, uniquingKeysWith: { first, _ in first })
            let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.snapshot = Snapshot(recipes: recipes, rows: rows, hosts: hosts, recipesByID: recipesByID, hostsByID: hostsByID)
        }
    }

    private struct Catalog: Sendable {
        var root: URL?
        var stamps: [String: SnapshotTailOpLog.FileStamp] = [:]
        var read: Loaded?
    }

    private static let catalog = Mutex<Catalog>(Catalog())

    public static func snapshot(dataRoot: URL? = nil) -> Snapshot { readLoaded(dataRoot: dataRoot).snapshot }

    public static var recipes: [Recipe] { snapshot().recipes }

    public static var rows: [AgentHostRow] { snapshot().rows }

    /// Effectful callers must not launch a retained stale catalog generation.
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

    /// Seed missing A2A recipes, but report unreadable existing files instead of replacing them.
    public static func recipe(for peer: AgentPeerContact) throws -> Recipe {
        try withLoaded { state -> Result<Recipe, ShapeError> in
            if let failure = state.problems["catalog"] { return .failure(ShapeError(description: failure)) }
            let file = folder(state.root).appendingPathComponent(peer.id + ".json")
            if FileManager.default.fileExists(atPath: file.path) {
                if let known = state.recipes.first(where: { $0.host.id == peer.id }) { return .success(known) }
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
                state.recipes.removeAll { $0.host.id == peer.id }
                state.recipes.append(recipe)
                state.problems[peer.id] = nil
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
        // Listed outside the lock: reading contacts reads host recipes.
        do {
            let peers = try AgentPeerStore(dataRoot: dataRoot).list().filter { $0.transport == .a2a }
            catalog.withLock { catalog in
                catalog = Catalog(root: dataRoot)
                _ = scan(dataRoot, a2a: peers)
            }
        } catch {
            let words = "Agent recipes could not read their saved contacts: " + error.localizedDescription
                + ". Repair agents/peers.json, then reload the recipe catalog."
            catalog.withLock { $0 = Catalog(root: dataRoot) }
            owe(dataRoot, id: "catalog", file: dataRoot.appendingPathComponent("agents/peers.json"), words: words, recipe: nil)
        }
    }

    public static func read(host: String?) -> JSONValue {
        let state = readLoaded()
        let folder = folder(state.root)
        if let failure = state.problems["catalog"] {
            return .object(["status": .string("unavailable"), "detail": .string(failure),
                "stale": .bool(!state.recipes.isEmpty), "folder": .string(folder.path),
                "problems": .object(state.problems.mapValues(JSONValue.string))])
        }
        guard let host else {
            return .object(["status": .string("ok"), "recipes": .array(state.recipes.map { recipe in .object([
                "host": .string(recipe.host.id), "name": .string(recipe.host.displayName), "route": .string(recipe.host.route.rawValue),
                "recipe_version": .int(Int64(recipe.recipeVersion)), "source": .string(recipe.source)]) }),
                "problems": .object(state.problems.mapValues(JSONValue.string)), "folder": .string(folder.path)])
        }
        guard let recipe = AgentHostDirectory.named(host, in: state.recipes, \.host) else { return unknown(host, state) }
        var result: [String: JSONValue] = ["status": .string("ok"), "host": .string(recipe.host.id),
            "path": .string(folder.appendingPathComponent(recipe.host.id + ".json").path),
            "recipe": (try? JSONValue.fromEncodable(recipe)) ?? .null]
        if let previous = try? JSONValue.parse(Data(contentsOf: folder.appendingPathComponent(recipe.host.id + ".previous.json"))) {
            result["previous"] = previous
        }
        return .object(result)
    }

    public static func write(host: String, document: JSONValue, undoing receipt: JSONValue? = nil) -> JSONValue {
        let given: Recipe
        do { given = try validated(document) }
        catch { return refused("invalid_recipe",
            "recipe doesn't match a recipe's shape: \(error). Start from agent.recipe's recipe and change only what you mean to.") }
        return withLoaded { state in
            let id = AgentHostDirectory.named(host, in: state.recipes, \.host)?.host.id ?? host
            guard let index = state.recipes.firstIndex(where: { $0.host.id == id }) else {
                guard receipt == nil, validID(id), given.host.id == id else { return unknown(host, state) }
                let file = folder(state.root).appendingPathComponent(id + ".json")
                do { return try CredentialFileLock.withLock(file) {
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
                        return refused("existing_recipe", "\(file.path) is a symbolic link. Replace it with a regular file before writing its recipe.")
                    }
                    // Preserve unreadable files instead of overwriting unseen content.
                    if FileManager.default.fileExists(atPath: file.path) {
                        let previous = folder(state.root).appendingPathComponent(id + ".previous.json")
                        try? FileManager.default.removeItem(at: previous)
                        try FileManager.default.moveItem(at: file, to: previous)
                    }
                    var saved = given
                    saved.recipeVersion = 1
                    saved.source = "written"
                    saved.updatedAt = ISO8601DateFormatter().string(from: Date())
                    saved.digest = try saved.hostDigest
                    try write(saved, to: file)
                    state.recipes.append(saved)
                    state.problems[id] = nil
                    return .object(["status": .string("written"), "changed": .bool(true), "host": .string(id),
                        "recipe_version": .int(1), "host_digest": .string(try saved.hostDigest), "path": .string(file.path),
                        "undo_unavailable": .string("This new recipe has no previous version; its file is \(file.path).")])
                } } catch { return writeFailed(file: file, previous: nil, error: error) }
            }
            let file = folder(state.root).appendingPathComponent(id + ".json")
            let previous = folder(state.root).appendingPathComponent(id + ".previous.json")
            do {
                return try CredentialFileLock.withLock(file) {
                    // A concurrent hand edit wins and must never be overwritten unseen.
                    let onDisk = try validated(file: file)
                    guard onDisk == state.recipes[index] else {
                        if onDisk.host.id == id { state.recipes[index] = onDisk }
                        return refused("stale_recipe", "\(file.path) changed since this app read it; read it again.")
                    }
                    var saved = state.recipes[index]
                    let currentHostDigest = try saved.hostDigest
                    if case .object(let receipt) = receipt,
                       receipt["host"] != .string(id) || receipt["recipe_version"] != .int(Int64(saved.recipeVersion))
                        || receipt["host_digest"] != .string(currentHostDigest) {
                        return refused("stale_recipe", "The recipe changed after that receipt. Read it again with agent.recipe.")
                    }
                    guard given.host.id == saved.host.id else { return refused("invalid_recipe", "host.id stays \(saved.host.id).") }
                    // Explicit undo accepts the retained version without requiring its version to advance.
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
                        return .object(["status": .string("unchanged"), "changed": .bool(false), "host": .string(id),
                                        "recipe_version": .int(Int64(saved.recipeVersion)), "detail": .string(
                                            "That is the recipe as it is. Nothing was written.")])
                    }
                    try commit(&saved, host: given.host, source: "written", file: file, previous: previous)
                    state.recipes[index] = saved
                    var receipt: [String: JSONValue] = ["status": .string("written"), "changed": .bool(true), "host": .string(id),
                        "recipe_version": .int(Int64(saved.recipeVersion)), "host_digest": .string(try saved.hostDigest),
                        "fields_changed": .array(changed.map(JSONValue.string)),
                        "path": .string(file.path), "previous": .string(previous.path),
                        "detail": .string((restored.map { "Restored \(saved.host.displayName)'s recipe version \($0) as version \(saved.recipeVersion). " }
                            ?? "\(saved.host.displayName)'s recipe is version \(saved.recipeVersion) now. ")
                            + """
                                One call undoes it: app {action: undo}. A contact reached by it reads Unverified since the recipe changed until its \
                                next message proves it.
                                """)]
                    if let restored { receipt["restored_version"] = .int(Int64(restored)) }
                    return .object(receipt)
                }
            } catch { return writeFailed(file: file, previous: previous, error: error) }
        }
    }

    /// Learn only over the exact recipe the dry run started from; concurrent authored edits win.
    public static func learn(_ started: Recipe, host: AgentHostRow) throws -> Recipe {
        try withLoaded { state -> Result<Recipe, ShapeError> in
            let file = folder(state.root).appendingPathComponent(started.host.id + ".json")
            let previous = folder(state.root).appendingPathComponent(started.host.id + ".previous.json")
            let moved = ShapeError(description: "\(file.path) changed since the dry run read it; read it again with agent.recipe")
            guard let index = state.recipes.firstIndex(of: started) else { return .failure(moved) }
            do {
                return try CredentialFileLock.withLock(file) {
                    guard try validated(file: file) == started else { return .failure(moved) }
                    var saved = started
                    try commit(&saved, host: host, source: "learned", file: file, previous: previous)
                    state.recipes[index] = saved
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
        guard saved.recipeVersion > 0, !next.overflow else {
            throw ShapeError(description: "Recipe version cannot be incremented; preserve and repair \(file.path) before writing")
        }
        if source != "re-seeded" {
            saved.authoredFields = Array(Set(saved.authoredFields ?? []).union(JSONValue.differences(
                try JSONValue.fromEncodable(saved.host), try JSONValue.fromEncodable(host)))).sorted()
        }
        saved.host = host
        saved.recipeVersion = next.partialValue
        saved.updatedAt = ISO8601DateFormatter().string(from: Date())
        saved.source = source
        saved.digest = try saved.hostDigest
        try SwiftNativePersistenceCore.writeDataAtomicDurable(Data(contentsOf: file), to: previous)
        try write(saved, to: file)
    }

    private static func refused(_ reason: String, _ detail: String) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string(reason), "changed": .bool(false), "detail": .string(detail + " Nothing was written.")])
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
        guard recipe.recipeVersion > 0, recipe.recipeVersion < Int.max else {
            throw ShapeError(description: "recipeVersion must be positive and leave room for the next version; existing bytes were preserved")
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

    private static func readLoaded(dataRoot: URL? = nil) -> Loaded {
        let cached: (root: URL, stamps: [String: SnapshotTailOpLog.FileStamp], read: Loaded)? = catalog.withLock { state in
            guard let root = state.root, let read = state.read, read.root == root else { return nil }
            return (root, state.stamps, read)
        }
        if let cached, let currentStamps = stamps(folder(cached.root)), currentStamps == cached.stamps {
            let verified = catalog.withLock { state -> Loaded? in
                guard state.root == cached.root, let read = state.read, read.root == cached.root,
                      state.stamps == currentStamps else { return nil }
                return read
            }
            if let verified { return verified }
        }
        return catalog.withLock { state in
            let root = state.root ?? dataRoot ?? PersistenceCore.defaultDataRoot()
            let before = stamps(folder(root))
            let current: Loaded
            if let read = state.read, read.root == root, let before, before == state.stamps {
                current = read
            } else {
                current = scan(root, seedMissing: state.root == nil)
                let after = stamps(folder(root))
                state = Catalog(root: current.root, stamps: after ?? [:], read: after != nil && after == before ? current : nil)
            }
            state.root = current.root
            return current
        }
    }

    private static func withLoaded<T: Sendable>(dataRoot: URL? = nil, _ body: @Sendable (inout Loaded) -> T) -> T {
        catalog.withLock { catalog in
            let root = catalog.root ?? dataRoot ?? PersistenceCore.defaultDataRoot()
            let before = stamps(folder(root))
            var current: Loaded
            if let read = catalog.read, read.root == root, let before, before == catalog.stamps {
                current = read
            } else {
                current = scan(root, seedMissing: catalog.root == nil)
                let after = stamps(folder(root))
                catalog = Catalog(root: current.root, stamps: after ?? [:], read: after != nil && after == before ? current : nil)
            }
            catalog.root = current.root
            return body(&current)
        }
    }

    /// Any uninspectable recipe identity invalidates the retained catalog.
    private static func stamps(_ folder: URL) -> [String: SnapshotTailOpLog.FileStamp]? {
        guard let own = SnapshotTailOpLog.fileStamp(folder) else { return nil }
        var stamps = ["": own]
        guard case .present = own else { return stamps }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names where name.hasSuffix(".json") {
            guard let stamp = SnapshotTailOpLog.fileStamp(folder.appendingPathComponent(name)) else { return nil }
            stamps[name] = stamp
        }
        return stamps
    }

    private static func folder(_ root: URL) -> URL { root.appendingPathComponent("agents/recipes", isDirectory: true) }

    private static let shippedHosts = Result<[AgentHostRow], Error> {
        guard let file = Bundle.module.url(forResource: "agent-hosts", withExtension: "json") else {
            throw ShapeError(
                description: "The bundled agent-hosts.json seed is missing; tell the user this copy of NativeAgent is missing its agent host recipes")
        }
        return try JSONValue.parse(Data(contentsOf: file)).decodedExactly(as: [AgentHostRow].self)
    }

    private static func scan(_ root: URL, a2a peers: [AgentPeerContact] = [], seedMissing: Bool = true) -> Loaded {
        let folder = folder(root)
        let shipped: [AgentHostRow]
        do { shipped = try shippedHosts.get() }
        catch {
            // Saved recipes validate against the shipped ids, so none can be read without them.
            let words = "The shipped agent host recipes could not be read: \(error). Reinstall NativeAgent; no recipe was read or seeded."
            owe(root, id: "catalog", file: folder, words: words, recipe: nil)
            return Loaded(root: root, recipes: [], problems: ["catalog": words])
        }
        let order = shipped.map(\.id)
        let build = NativeAgentBuildIdentity.current
        var hosts = shipped + peers.map(AgentHostDirectory.seed)
        var seedProblems: [String: String] = [:]
        do {
            guard let file = Bundle.module.url(forResource: "grok-routine", withExtension: "json") else {
                throw ShapeError(
                    description: "The bundled grok-routine.json seed is missing; tell the user this copy of NativeAgent is missing its Grok navigation seed")
            }
            let routine = try JSONValue.parse(Data(contentsOf: file)).decodedExactly(as: AgentHostRow.GrokRoutine.self)
            if let index = hosts.firstIndex(where: { $0.id == "grok-bot" }) { hosts[index].grokRoutine = routine }
        } catch {
            seedProblems["grok-bot"] = "Grok Bot's navigation seed could not be read: \(error.localizedDescription)"
            // Do not seed a missing/invalid shipped recipe over the agent's saved one.
            hosts.removeAll { $0.id == "grok-bot" }
        }
        if seedMissing {
            for host in hosts { seed(host, in: folder, from: "\(build.version) (\(build.build))") }
        }
        var recipes: [Recipe] = [], problems = seedProblems
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch {
            let words = "Agent recipe catalog could not be enumerated at \(folder.path): \(error.localizedDescription). Repair access and reload the catalog."
            problems["catalog"] = words
            owe(root, id: "catalog", file: folder, words: words, recipe: nil)
            return Loaded(root: root, recipes: [], problems: problems)
        }
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard validID(id) else { continue }
            let why: String
            do {
                let path = folder.appendingPathComponent(name)
                let recipe = try CredentialFileLock.withLock(path) { try validated(file: path) }
                if recipe.host.id == id { recipes.append(recipe); continue }
                why = "host.id is not \(id)"
            } catch { why = "\(error)" }
            problems[id] = "agents/recipes/\(name) doesn't read as a recipe: \(why). Write its whole recipe with "
                + "agent.recipe_write, which keeps this file as \(id).previous.json; until then this app doesn't know \(id)."
            owe(root, id: id, file: folder.appendingPathComponent(name), words: problems[id]!,
                recipe: hosts.first { $0.id == id })
        }
        // Keep the shipped recipes' order so name resolution precedence stays stable.
        recipes.sort { (order.firstIndex(of: $0.host.id) ?? order.count, $0.host.id) < (order.firstIndex(of: $1.host.id) ?? order.count, $1.host.id) }
        return Loaded(root: root, recipes: recipes, problems: problems)
    }

    private static func seed(_ host: AgentHostRow, in folder: URL, from build: String) {
        let file = folder.appendingPathComponent(host.id + ".json")
        var fresh = Recipe(recipeVersion: 1, seededFrom: build, updatedAt: ISO8601DateFormatter().string(from: Date()),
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
        } catch {
            owe(folder.deletingLastPathComponent().deletingLastPathComponent(), id: host.id, file: file,
                words: "\(file.path) could not be seeded: \(error.localizedDescription)", recipe: host)
        }
    }

    /// Objects merge by field; an authored value (including an array or deletion) stays whole.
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

    private static func owe(_ root: URL, id: String, file: URL, words: String, recipe host: AgentHostRow?) {
        var call = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(file.path)])])
        if let host {
            var seeded = Recipe(recipeVersion: 1, seededFrom: "seed", updatedAt: "", source: "seeded", digest: "", host: host, seedHost: host,
                authoredFields: [])
            do {
                seeded.digest = try seeded.hostDigest
                call = ToolFailureError.call("app", ["action": .string("agent.recipe_write"),
                    "args": .object(["host": .string(id), "recipe": try JSONValue.fromEncodable(seeded)])])
            } catch { nativeLog("AgentRecipeStore: %@ has no valid repair seed identity: %@", id, error.localizedDescription) }
        }
        RepairOwed.owe(root, id: "agent-recipe:" + UUID().uuidString.lowercased(), kind: .act,
            operation: "agent.recipe:" + id, owner: file.path,
            words: words + (host == nil ? " Read it, then pass the whole corrected recipe to agent.recipe_write {host: \"\(id)\", recipe}." : ""),
            lever: "agent.recipe_write", nextCall: call)
    }

    private static func write(_ recipe: Recipe, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try SwiftNativePersistenceCore.writeDataAtomicDurable(encoder.encode(recipe), to: file)
        RepairOwed.settle(file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
            operation: "agent.recipe:" + recipe.host.id, evidence: .init(source: file.path, id: recipe.digest))
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}
