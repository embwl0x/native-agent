import CryptoKit
import Darwin
import Foundation
import GRDB
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatHistoryIndex.swift` | `ChatHistoryIndex`: every saved conversation as it was read, once, through its one reader (`StandingTranscript`). A file only grows, so of the one it knows it projects again only the rows that are new and those a new note lies on; a file that took another's place is read whole. Launch reads what changed while the app was closed and tells how much it read |

public final class ChatHistoryIndex: Sendable {
    struct Manifest: Sendable {
        struct Row: Sendable {
            let ending: Int
            let noted: Int
            let line: Int?
            let link: HistoryExchange.Link?
            var opening: Int? { link?.opening }
            var closing: Bool? { link?.closing }
        }

        let file: Int
        let stamp: SnapshotTailOpLog.FileStamp
        let rows: [Row]
        let lines: [Int]

        init(file: Int, stamp: SnapshotTailOpLog.FileStamp, rows: [Row]) {
            (self.file, self.stamp, self.rows) = (file, stamp, rows)
            lines = rows.compactMap(\.line)
        }

        func grew(into now: SnapshotTailOpLog.FileStamp) -> Bool {
            guard case .present(let device, let inode, let size, _, _, _, _) = stamp,
                  case .present(let nowDevice, let nowInode, let nowSize, _, _, _, _) = now else { return false }
            return device == nowDevice && inode == nowInode && size <= nowSize
        }
    }

    struct Absorption: Sendable {
        fileprivate(set) var pool: DatabasePool?
        fileprivate var manifests: [String: Manifest] = [:]
        var integrity: [Int: Integrity] = [:]
    }

    struct Tally: Sendable {
        var rows = 0
        var bytes = 0
        var words = 0
    }

    public static func shared(dataRoot: URL) -> ChatHistoryIndex {
        let root = dataRoot.resolvingSymlinksInPath().standardizedFileURL
        return registry.withLock { indices in
            if let index = indices[root.path] { return index }
            let index = ChatHistoryIndex(dataRoot: root)
            indices[root.path] = index
            return index
        }
    }

    public static func absorb(_ file: URL, dataRoot: URL) {
        let index = shared(dataRoot: dataRoot)
        index.pending.withLock { pending in
            pending.paths.insert(file)
            if pending.worker == nil {
                pending.worker = Task.detached(priority: .utility) { index.absorbPending() }
            }
        }
    }

    private func absorbPending() {
        while let file = pending.withLock({ pending -> URL? in
            if let file = pending.paths.popFirst() { return file }
            pending.worker = nil
            return nil
        }) {
            do { try ensureAbsorbed(at: file) }
            catch is CancellationError { }
            catch { noteStoreError(error) }
        }
        NotificationCenter.default.post(Absorbed())
    }

    struct Absorbed: BodySignal {}

    static func joinPendingAbsorptions() async {
        for index in registry.withLock({ Array($0.values) }) {
            while let worker = index.pending.withLock({ $0.worker }) {
                await worker.value
            }
        }
    }

    struct LaunchInventory: Sendable {
        let started: Date
        let hot: [URL]
        let archivedIDs: Set<String>
        var versions: [URL: SnapshotTailOpLog.FileStamp] = [:]
        let files: Int
        var repairs: [URL] = []
        var missing: [String] = []
    }

    func prepareLaunch() throws -> LaunchInventory {
        let started = Date()
        return try absorption.withLock { _ in
            try Task.checkCancellation()
            let catalog = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
            let hot: [URL]
            do {
                hot = try FileManager.default.contentsOfDirectory(
                    at: dataRoot.appendingPathComponent("chat/messages", isDirectory: true),
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ).filter { $0.pathExtension == "jsonl" }
            } catch CocoaError.fileReadNoSuchFile { hot = [] }
            let files = hot + catalog.files.values.flatMap { $0 }
            var inventory = LaunchInventory(started: started, hot: hot, archivedIDs: catalog.sessionIDs, files: files.count)
            var present = Set<String>()
            var readable: [(path: String, file: URL, stamp: SnapshotTailOpLog.FileStamp)] = []
            for (offset, file) in files.enumerated() {
                try Task.checkCancellation()
                let path = key(file)
                var info = stat()
                var result = unsafe lstat(file.path, &info)
                if result == 0, info.st_mode & S_IFMT == S_IFLNK {
                    result = unsafe stat(file.path, &info)
                } else if result == 0, offset < hot.count, info.st_mode & S_IFMT == S_IFREG {
                    inventory.versions[file] = SnapshotTailOpLog.FileStamp(info)
                }
                guard result == 0 else {
                    let code = errno
                    if code != ENOENT && code != ENOTDIR { present.insert(path) }
                    noteStoreError(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
                    continue
                }
                guard present.insert(path).inserted else { continue }
                guard access(file.path, R_OK) == 0 else {
                    noteStoreError(CocoaError(.fileReadNoPermission))
                    continue
                }
                readable.append((path, file, SnapshotTailOpLog.FileStamp(info)))
            }
            do {
                let known = try savedStamps()
                try Task.checkCancellation()
                inventory.missing = known.keys.filter { !present.contains($0) }
                for (path, file, stamp) in readable.sorted(by: { $0.stamp.modifiedSeconds > $1.stamp.modifiedSeconds }) where known[path] != stamp {
                    inventory.repairs.append(file)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { noteStoreError(error) }
            return inventory
        }
    }

    func repairHistory(_ inventory: LaunchInventory) async {
        let before = tally.withLock { $0 }
        for file in inventory.repairs {
            if Task.isCancelled { return }
            do { try ensureAbsorbed(at: file) }
            catch is CancellationError { return }
            catch { noteStoreError(error) }
            await Task.yield()
        }
        do { try absorption.withLock { held in try prune(inventory.missing.filter { held.manifests[$0] == nil }) } }
        catch { noteStoreError(error) }
        if !inventory.repairs.isEmpty { NotificationCenter.default.post(Absorbed()) }
        let now = tally.withLock { $0 }
        let seconds = Date().timeIntervalSince(inventory.started)
        let storeError = self.storeError.withLock { $0 }, builtAgain = self.builtAgain.withLock { $0 }
        OrganPulse.record("history_index", found: now.rows - before.rows,
            note: "\(inventory.files) transcripts, \(inventory.repairs.count) candidates, \(now.rows - before.rows) rows projected, "
                + "\(now.bytes - before.bytes) bytes hashed, \(now.words - before.words) words counted, \(String(format: "%.1f", seconds)) s"
                + (builtAgain.map { "; built again from the transcripts: \($0)" } ?? "") + (storeError.map { "; not durable: \($0)" } ?? ""))
    }

    private func ensureAbsorbed(at file: URL) throws {
        try absorption.withLock { held in _ = try manifest(of: file, &held) }
    }

    func picture(of files: [URL]) throws -> HistoryPicture {
        try absorption.withLock { held in
            let (read, failed) = try manifests(of: files, &held)
            return try picture(read, failed: failed, in: held.pool)
        }
    }

    func manifests(of files: [URL], _ held: inout Absorption) throws -> (read: [URL: Manifest], failed: [URL: any Error]) {
        var read: [URL: Manifest] = [:], failed: [URL: any Error] = [:]
        for file in files {
            do { read[file] = try manifest(of: file, &held) }
            catch is CancellationError { throw CancellationError() }
            catch let error as DatabaseError where Self.isDamage(error) { throw error }
            catch { failed[file] = error }
        }
        return (read, failed)
    }

    private func manifest(of file: URL, _ held: inout Absorption) throws -> Manifest {
        let path = key(file)
        guard let stamp = SnapshotTailOpLog.fileStamp(file), stamp != .absent else { throw CocoaError(.fileReadNoSuchFile) }
        guard access(file.path, R_OK) == 0 else { throw CocoaError(.fileReadNoPermission) }
        let pool = try openDatabase()
        if held.pool !== pool { (held.pool, held.manifests, held.integrity) = (pool, [:], [:]) }
        let previous = try held.manifests[path] ?? savedManifest(path, in: pool)
        if let previous, previous.stamp == stamp {
            held.manifests[path] = previous
            return previous
        }
        _ = try SessionHistoryReader(dataRoot: dataRoot).transcriptPath(for: StandingTranscripts.session(file), transcriptURL: file)
        guard let transcript = try StandingTranscripts.whole(StandingTranscripts.session(file), at: file, keeping: false) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let manifest = try settle(path, transcript, after: previous, in: pool)
        held.manifests[path] = manifest
        return manifest
    }

    static func hash(_ line: Data) -> Data { Data(SHA256.hash(data: line).prefix(16)) }

    static func rest() -> Int {
        registry.withLock { Array($0.values) }.reduce(0) { given, index in
            _ = index.absorption.withLockIfAvailable { $0.manifests = [:] }
            let said = index.said.withLock { said in
                let given = said
                said = nil
                return given
            }
            return given + (said?.heldBytes ?? 0)
        }
    }

    func noteStoreError(_ error: any Error) {
        storeError.withLock { $0 = error.localizedDescription }
        OrganPulse.record("history_index", .failed, note: "not durable: \(error.localizedDescription)")
    }

    func key(_ file: URL) -> String {
        let path = file.standardizedFileURL.path
        guard let tail = NativeAgentWorkspaceRoot.relativePath(path, under: dataRoot.path), !tail.isEmpty else { return path }
        return tail
    }

    private static let registry = Mutex([String: ChatHistoryIndex]())

    private let pending = Mutex<(paths: Set<URL>, worker: Task<Void, Never>?)>(([], nil))
    let absorption = Mutex(Absorption())
    private let storeError = Mutex<String?>(nil)
    let dataRoot: URL
    let said = Mutex<SaidLines?>(nil)
    let tally = Mutex(Tally())
    let database = Mutex<(pool: DatabasePool?, damaged: Bool)>((nil, false))
    let builtAgain = Mutex<String?>(nil)

    private init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }
}

private extension SnapshotTailOpLog.FileStamp {
    var modifiedSeconds: Int {
        guard case .present(_, _, _, let seconds, _, _, _) = self else { return 0 }
        return seconds
    }
}
