import Darwin
import DeskCore
import Foundation
import GRDB
import MindCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LifeCapture.swift` | One reading of the whole life: the experience and cognition stores at one instant, selected files from the captured conversations, unchanged files in verified packs stay there and the profile is staged with memory, the contacts go as who they are, a folder its tools can make again stays, and what is left out is named with its reason |

actor LifeCapture {
    let root: URL
    let data: URL
    let held: [String: CopyRow]
    var rows: [String: CopyRow] = [:]
    var links: [CopyLink] = []
    var withheld: [WithheldFile] = []
    var staged: [(path: String, stamp: String?, mode: Int)] = []
    var databases: [String] = []
    private var selections: [String: [String]] = [:]
    var taken: Set<String> = []

    init(root: URL, stage: URL, held: [String: CopyRow]) {
        self.root = root
        data = stage.appendingPathComponent("data", isDirectory: true)
        self.held = held
    }

    func capture(id: String, reason: String, createdAt: String) async throws -> (manifest: CopyManifest, memories: Int?) {
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let persona = PersistenceCore.defaultPersonaRoot(dataRoot: root).standardizedFileURL
        if try CopyFiles.exists(persona) { try await take(persona, "persona") }
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try await holdAttention(Set(children.map(\.lastPathComponent)))
        for child in children where child.lastPathComponent != "persona" {
            try Task.checkCancellation()
            let name = child.lastPathComponent
            if name == "chat" { try await takeConversations(child) }
            let lock: URL? = switch name {
            case "agents": AgentJobStore(dataRoot: root).fileURL
            case "clock": OneClock.savedTimesURL(dataRoot: root)
            case "desk": DeskStore(dataRoot: root).opsPath
            case "make": child
            default: nil
            }
            if let lock { try await DurableFiles.withFileLock(lock) { try await self.take(child, name) } }
            else { try await take(child, name) }
        }
        try takePeople()
        try leaveJournals()
        let memories = try Self.countMemories(in: data)
        try settleStaged()
        let manifest = CopyManifest(
            id: id, kind: "offdisk_backup", createdAt: createdAt, reason: reason,
            copied: Set(rows.keys.compactMap { $0.split(separator: "/").first.map(String.init) }).sorted(),
            files: rows.values.sorted { $0.path < $1.path }, links: links.sorted { $0.path < $1.path },
            lifeID: try DataRootLife.current(in: root), personaRoot: persona.path, dataRoot: root.standardizedFileURL.path,
            agent: CopyPlace.agentName(in: data), mac: CopyPlace.macName(),
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            withheld: withheld.sorted { $0.path < $1.path })
        return (manifest, memories)
    }

    private static let core: Set<String> = ["memory", "chat", "cognition", "experiences", "clock", "desk"]

    static func isExtra(_ path: String) -> Bool { path.split(separator: "/").first.map { !Self.core.contains(String($0)) } == true }

    private func takePeople() throws {
        let path = AgentPeerStore.peoplePath
        do {
            guard let people = try AgentPeerStore(dataRoot: root).people() else { return }
            try discard(path)
            let copy = data.appendingNativeRelativePath(path)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try people.write(to: copy)
            staged.append((path, nil, 0o600))
        } catch {
            guard !DiskRoom.full(error) else { throw error }
            withheld.append(WithheldFile(path: "agents/peers.json", reason: "my contacts could not be read: " + String(error.localizedDescription.prefix(200))))
        }
    }

    private func takeConversations(_ chat: URL) async throws {
        let together = ["sessions.json", "messages", "archive"]
        try await DurableFiles.withFileLock(DataRootPaths.chatSessionIndex(in: root)) {
            for name in together { try await self.take(chat.appendingPathComponent(name), "chat/" + name) }
        }
        try await take(chat.appendingPathComponent("session_state"), "chat/session_state")
        taken.formUnion(together.map { "chat/" + $0 })
        taken.insert("chat/session_state")
        let files = try MacChatFiles.heldIDs(root)
        var ids = Set<String>()
        for row in rows.values where Self.bearsFiles(row.path) { ids.formUnion(row.selections ?? []) }
        for item in staged where Self.bearsFiles(item.path) {
            try Task.checkCancellation()
            let found = try MacChatFiles.named(files, in: data.appendingNativeRelativePath(item.path))
            selections[item.path] = found.sorted()
            ids.formUnion(found)
        }
        let pinned = try await MacChatFiles.shared.pin(ids, root: root, into: data)
        withheld += pinned.excluded
        staged += pinned.files
    }

    private static func bearsFiles(_ path: String) -> Bool {
        if CopySummary.conversation(in: path) != nil { return true }
        return path.hasPrefix("chat/session_state/") && path.hasSuffix(".json") && (path as NSString).lastPathComponent.hasPrefix("turn-")
    }

    private func take(_ url: URL, _ path: String) async throws {
        guard path != MacChatFiles.held, !taken.contains(path) else { return }
        switch CopyLaw.standing(of: path) {
        case .stays, .rebuilt: return
        case .looksLikeKey:
            withheld.append(WithheldFile(path: path, reason: CopyLaw.lookedLikeKey))
            return
        case .held: break
        }
        guard CopyFiles.isValidPath(path) else {
            withheld.append(WithheldFile(path: path, reason: "its name or the length of its path cannot be written in a copy"))
            return
        }
        do { try await takeHeld(url, path) } catch is CancellationError { throw CancellationError() } catch {
            guard Self.isExtra(path), !DiskRoom.full(error) else { throw error }
            for item in [path, String(path.dropLast(".jsonl".count)) + "_base.json"] where item == path || path.hasSuffix(".jsonl") {
                try discard(item)
            }
            if try CopyFiles.exists(url) { withheld.append(WithheldFile(path: path, reason: "it could not be read: " + String(error.localizedDescription.prefix(200)))) }
        }
    }

    func discard(_ path: String) throws {
        let copy = data.appendingNativeRelativePath(path)
        guard let info = try CopyFiles.entry(copy), info.st_mode & S_IFMT != S_IFDIR else { return }
        try FileManager.default.removeItem(at: copy)
        staged.removeAll { $0.path == path }
    }

    private func takeHeld(_ url: URL, _ path: String) async throws {
        guard let info = try CopyFiles.entry(url) else { return }
        if Self.bearsFiles(path), info.st_mode & S_IFMT != S_IFREG { throw CocoaError(.fileReadCorruptFile) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            links.append(CopyLink(path: path, target: try FileManager.default.destinationOfSymbolicLink(atPath: url.path)))
        case S_IFDIR: try await takeFolder(url, path)
        case S_IFREG:
            if LockSidecars.isSidecar(url, at: path) { return }
            try await takeFile(url, path, info)
        default: withheld.append(WithheldFile(path: path, reason: "it is a connection or a device, not a file"))
        }
    }

    private func takeFolder(_ url: URL, _ path: String) async throws {
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .sorted { ($0.lastPathComponent == "sessions.jsonl" ? 0 : 1, $0.lastPathComponent) < ($1.lastPathComponent == "sessions.jsonl" ? 0 : 1, $1.lastPathComponent) }
        let names = Set(children.map(\.lastPathComponent))
        if Self.isExtra(path), CopyLaw.canBeMadeAgain(url.lastPathComponent, holding: names) {
            withheld.append(WithheldFile(path: path, reason: CopyLaw.madeAgainWords))
            return
        }
        try FileManager.default.createDirectory(at: data.appendingNativeRelativePath(path), withIntermediateDirectories: true)
        for child in children {
            try Task.checkCancellation()
            let name = child.lastPathComponent
            if name == ".DS_Store" || (name.hasPrefix(".") && name.hasSuffix(".tmp")) { continue }
            if name.hasSuffix("_base.json"), names.contains(String(name.dropLast("_base.json".count)) + ".jsonl") { continue }
            if let sidecar = ["-wal", "-shm", "-journal"].first(where: name.hasSuffix) {
                let base = String(name.dropLast(sidecar.count))
                if names.contains(base), (try? Self.walMode(url.appendingPathComponent(base))).flatMap({ $0 }) != nil { continue }
            }
            try await take(child, path + "/" + name)
        }
    }

    private func takeFile(_ url: URL, _ path: String, _ info: stat) async throws {
        guard url.pathExtension == "jsonl" else {
            if keep(path, info) { return }
            let locked = url.pathExtension != "lock" && (path == "chat/sessions.json"
                || ["memory/", "chat/messages/", "chat/session_state/", "chat/archive/"].contains(where: path.hasPrefix))
            if locked { try await DurableFiles.withFileLock(url) { try await self.stage(url, path) } }
            else { try stage(url, path) }
            return
        }
        let base = url.deletingPathExtension().lastPathComponent + "_base.json"
        let baseURL = url.deletingLastPathComponent().appendingPathComponent(base)
        let basePath = String(path.dropLast(url.lastPathComponent.count)) + base
        if let baseInfo = try CopyFiles.entry(baseURL) {
            if let file = unchanged(path, info), let other = unchanged(basePath, baseInfo) {
                rows[path] = file
                rows[basePath] = other
                return
            }
        } else if keep(path, info) { return }
        try await DurableFiles.withFileLock(url) {
            try await self.stage(url, path)
            try await self.stage(baseURL, basePath)
        }
    }

    private func unchanged(_ path: String, _ info: stat) -> CopyRow? {
        guard let row = held[path], let stamp = row.stamp, stamp == CopyStamp.of(info) else { return nil }
        if Self.bearsFiles(path), row.selections == nil { return nil }
        return row
    }

    private func keep(_ path: String, _ info: stat) -> Bool {
        guard let row = unchanged(path, info) else { return false }
        rows[path] = row
        return true
    }

    private func stage(_ url: URL, _ path: String) throws {
        guard let before = try CopyFiles.entry(url), before.st_mode & S_IFMT == S_IFREG else { return }
        let copy = data.appendingNativeRelativePath(path)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mode = Int(before.st_mode & 0o777)
        if !["json", "jsonl"].contains(url.pathExtension), let wal = try Self.walMode(url) {
            if try !wal || CopyFiles.exists(URL(fileURLWithPath: url.path + "-wal")) { try CopyFiles.copySQLite(from: url, to: copy) }
            else { try FileManager.default.copyItem(at: url, to: copy) }
            databases.append(path)
            staged.append((path, nil, mode))
            return
        }
        try FileManager.default.copyItem(at: url, to: copy)
        let after = try CopyFiles.entry(url)
        staged.append((path, after.map(CopyStamp.of) == CopyStamp.of(before) ? CopyStamp.of(before) : nil, mode))
    }

    static func walMode(_ url: URL) throws -> Bool? {
        guard try CopyFiles.entry(url).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 20) ?? Data()
        guard header.count == 20, header.prefix(16) == Data("SQLite format 3\u{0}".utf8) else { return nil }
        return header[18] == 2
    }

    static func countMemories(in data: URL) throws -> Int? {
        let memory = data.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)
        guard try CopyFiles.exists(memory) else {
            throw CopyFiles.error(422, "My memory is not where it should be, so there is no whole life to copy.")
        }
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: memory.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM memories WHERE status = 'active'") }
    }

    private func settleStaged() throws {
        for item in staged {
            try Task.checkCancellation()
            let copy = data.appendingNativeRelativePath(item.path)
            if let earlier = held[item.path], let stamp = item.stamp, stamp == earlier.stamp,
               item.path.hasPrefix(MacChatFiles.held + "/") {
                rows[item.path] = earlier
                try FileManager.default.removeItem(at: copy)
                continue
            }
            let digest = try CopyFiles.digest(copy)
            var row = CopyRow(path: item.path, sizeBytes: digest.sizeBytes, sha256: digest.sha256, stamp: item.stamp, mode: item.mode, selections: selections[item.path])
            if let earlier = held[item.path], earlier.sizeBytes == row.sizeBytes, earlier.sha256 == row.sha256 {
                row.pack = earlier.pack
                if item.path != MemoryStorage.databaseRelativePath { try FileManager.default.removeItem(at: copy) }
            }
            rows[item.path] = row
        }
    }
}
