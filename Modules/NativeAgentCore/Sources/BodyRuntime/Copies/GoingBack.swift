import Darwin
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `GoingBack.swift` | Makes the next life ready beside this one while the agent keeps running: room first, each part brought down and read once, every file checked, links last |

enum GoingBack {
    struct Progress: Equatable, Sendable {
        var words: String
        var done: Int64
        var total: Int64
    }

    typealias Report = @Sendable (Progress) -> Void

    @concurrent static func prepare(_ copy: LifeCopy, root: URL, arriving: Bool, report: @escaping Report) async throws -> NextLife {
        report(Progress(words: "Looking at what the copy holds", done: 0, total: 0))
        try requireExchange(beside: root)
        let copy = try await withRecords(copy)
        let standing = CopyShelf.standing(of: copy)
        guard standing.isSound else { throw CopyFiles.error(422, "That copy \(standing.words). Nothing was changed.") }
        if let made = copy.summary?.version, let mine = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           made != "dev", released(made).compare(released(mine), options: .numeric) == .orderedDescending {
            throw CopyFiles.error(409, "That copy was made by NativeAgent \(made), and I am \(mine). Update me, then go back to it.")
        }
        return switch copy.form {
        case .earlier: try await ready(earlier: copy, root: root, arriving: arriving, report: report)
        case .packed: try await ready(packed: copy, root: root, arriving: arriving, report: report)
        case .folder, .point: try await ready(folder: copy, root: root, arriving: arriving, report: report)
        }
    }

    private static func released(_ version: String) -> String { String(version.prefix { $0 != "-" }) }

    static func withRecords(_ copy: LifeCopy) async throws -> LifeCopy {
        guard copy.form == .packed, copy.place.cloud, copy.trouble == nil else { return copy }
        try await CrossingPlan.bringDown(copy.url.appendingPathComponent(CopyReceipt.filename))
        var known = copy
        known.receipt = try CopyShelf.receipt(in: copy.url)
        known.summary = known.receipt?.summary
        for name in known.receipt?.packs ?? [] {
            let record = copy.place.folder.appendingPathComponent(name).appendingPathComponent(CopyReceipt.filename)
            if try CopyFiles.exists(record) { try await CrossingPlan.bringDown(record) }
        }
        return known
    }

    private static func requireExchange(beside root: URL) throws {
        let values = try root.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey])
        guard values.volumeSupportsSwapRenaming == true else {
            throw CopyFiles.error(409, "The disk my data is on cannot exchange two folders in one step, so I will not go back on it. Nothing was changed.")
        }
    }

    private static func plan(_ copy: LifeCopy, manifest: CopyManifest?, root: URL, arriving: Bool) throws -> NextLife {
        let across = (manifest?.withheld ?? []).filter { $0.reason != CopyLaw.lookedLikeKey }.map(\.path)
        let snapshot = CopyHistory.identity(manifest?.id)
        let saved = CopyHistory.identity(manifest?.lifeID)
        var ancestry = copy.ancestry ?? manifest?.ancestry
        if ancestry == nil, copy.form != .point {
            let mine = try copy.isOwn(root, manifest: manifest) || saved != nil && CopyHistory.identity(CopyHistory.lifeID(in: root)) == saved
            ancestry = try mine ? CopyHistory.start(in: root) : CopyHistory.origin(life: saved, snapshot: snapshot)
        }
        return NextLife(id: UUID(), copy: copy.id, at: copy.at, agent: copy.summary?.agent, arriving: arriving,
                        covers: copy.form == .point ? manifest?.copied : nil, across: across,
                        pointLife: copy.form == .point ? DataRootLife.life(of: manifest?.lifeID) : nil,
                        ancestry: snapshot.flatMap { ancestry?.following($0) } ?? ancestry)
    }

    static func remaining(_ life: NextLife, root: URL, staged: URL? = nil, checkingLive: Bool = true, planned: Set<String> = []) throws -> (room: CrossingPlan, local: CrossingPlan.Tree) {
        let local = try CrossingPlan.Tree(root: root, life: life, local: true, staged: staged, planned: planned)
        var room = CrossingPlan()
        try room.reserve(local.bytes, at: root)
        try room.reserve(local.changes, at: root)
        if let staged { try room.reserve(CrossingPlan.changes(in: staged), at: root) }
        if checkingLive, try life.covers != nil || CopyHistory.local(in: root, for: life) != nil {
            try room.reserve(CrossingPlan.changes(in: root), at: root)
        }
        return (room, local)
    }

    private static func room(for rows: [CopyRow], links: [CopyLink], of copy: LifeCopy, life: NextLife, root: URL) throws -> CrossingPlan {
        let planned = Set(rows.lazy.map(\.path).filter { $0.hasPrefix(MacChatFiles.held + "/") })
        var room = try remaining(life, root: root, planned: planned).room
        var bytes: Int64 = 0
        for link in links where life.covering(link.path) { bytes = try CrossingPlan.sum(bytes, 4096) }
        for row in rows {
            bytes = try CrossingPlan.sum(bytes, max(row.sizeBytes, 4096))
            if CrossingPlan.rewritten.contains(row.path) { bytes = try CrossingPlan.sum(bytes, row.sizeBytes) }
            if copy.place.cloud && copy.form == .folder {
                room.download(copy.url.appendingPathComponent("data").appendingNativeRelativePath(row.path))
            }
        }
        try room.reserve(bytes, at: root)
        if copy.form == .packed {
            for archive in copy.archives { room.download(archive) }
        }
        return room
    }

    private static func finish(_ life: NextLife, in next: URL, root: URL) async throws -> NextLife {
        guard try !life.covering(MemoryStorage.databaseRelativePath) || CopyFiles.exists(next.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)) else {
            throw CopyFiles.error(422, "The copy does not hold my memory, so I will not go back to it.")
        }
        try LifeCrossing.requireStores(in: next)
        let sessions = DataRootPaths.chatSessionIndex(in: next)
        if try CopyFiles.exists(sessions) { _ = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessions) }
        var ready = try await CopyHistory.carryLater(into: next, beside: root, life: life, downloading: true)
        let plan = try remaining(ready, root: root, staged: next)
        try plan.room.check()
        ready.localBytes = plan.local.bytes
        try Task.checkCancellation()
        sync()
        ready.whole = true
        try ready.save(in: next)
        return ready
    }

    private static func inFolder(
        _ life: NextLife, root: URL, room: CrossingPlan, _ fill: (URL) async throws -> Void
    ) async throws -> NextLife {
        try room.check()
        let next: URL
        do { next = try NextLife.open(life, beside: root) } catch { throw room.failure(error) }
        do {
            try await fill(next)
            return try await finish(life, in: next, root: root)
        } catch let cause {
            do { try await settle { try NextLife.discard(beside: root) } } catch {
                throw CopyFiles.error(500, cause.localizedDescription + " What I had prepared could not be deleted: " + error.localizedDescription)
            }
            throw room.failure(cause)
        }
    }

    private static func ready(packed copy: LifeCopy, root: URL, arriving: Bool, report: @escaping Report) async throws -> NextLife {
        let own = copy.url.appendingPathComponent(CopyReceipt.archiveName)
        report(Progress(words: "Bringing the copy down from iCloud", done: 0, total: 0))
        try await CrossingPlan.bringDown(own)
        let manifest = try copy.checkedManifest()
        var life = try plan(copy, manifest: manifest, root: root, arriving: arriving)
        let rows = manifest.files.filter { life.covering($0.path) }
        let total = rows.reduce(Int64(0)) { $0 + $1.sizeBytes }
        life.stagedBytes = total
        let room = try room(for: rows, links: manifest.links ?? [], of: copy, life: life, root: root)
        let packs = Dictionary(grouping: rows) { $0.pack ?? copy.url.lastPathComponent }
        return try await inFolder(life, root: root, room: room) { [life] next in
            var done: Int64 = 0
            for (number, name) in packs.keys.sorted().enumerated() {
                let archive = copy.place.folder.appendingPathComponent(name).appendingPathComponent(CopyReceipt.archiveName)
                let part = packs.count == 1 ? "" : ", part \(number + 1) of \(packs.count)"
                if try !CloudFiles.isHere(archive) {
                    report(Progress(words: "Bringing it down from iCloud" + part, done: done, total: total))
                    try await CrossingPlan.bringDown(archive)
                }
                let before = done
                let wanted = packs[name] ?? []
                var here: Int64 = 0
                var told: Int64 = 0
                try CopyArchive.unpack(archive, rows: wanted, into: next) { bytes in
                    here += bytes
                    guard here - told >= 32 * 1_048_576 else { return }
                    told = here
                    report(Progress(words: "Putting it together" + part, done: before + here, total: total))
                }
                done += here
            }
            try link(manifest, life: life, in: next, root: root)
        }
    }

    private static func ready(folder copy: LifeCopy, root: URL, arriving: Bool, report: @escaping Report) async throws -> NextLife {
        try await CrossingPlan.bringDown(copy.url.appendingPathComponent(CopyManifest.filename))
        let manifest = try copy.checkedManifest()
        var life = try plan(copy, manifest: manifest, root: root, arriving: arriving)
        let rows = manifest.files.filter { life.covering($0.path) }
        let total = rows.reduce(Int64(0)) { $0 + $1.sizeBytes }
        life.stagedBytes = total
        let room = try room(for: rows, links: manifest.links ?? [], of: copy, life: life, root: root)
        let data = copy.url.appendingPathComponent("data", isDirectory: true)
        return try await inFolder(life, root: root, room: room) { [life] next in
            var done: Int64 = 0
            for (number, row) in rows.enumerated() {
                try Task.checkCancellation()
                let source = data.appendingNativeRelativePath(row.path)
                let destination = next.appendingNativeRelativePath(row.path)
                if copy.place.cloud { try await CrossingPlan.bringDown(source) }
                try CopyFiles.requireFile(source)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: destination)
                guard try CopyFiles.digest(destination) == (row.sizeBytes, row.sha256) else {
                    throw CopyFiles.error(422, "\(row.path) in the copy does not match its checksum.")
                }
                done += row.sizeBytes
                if number.isMultiple(of: 200) { report(Progress(words: "Putting it together", done: done, total: total)) }
            }
            try link(manifest, life: life, in: next, root: root)
        }
    }

    private static func ready(earlier copy: LifeCopy, root: URL, arriving: Bool, report: @escaping Report) async throws -> NextLife {
        var life = try plan(copy, manifest: nil, root: root, arriving: arriving)
        let held = try CrossingPlan.Tree(root: copy.url, life: life, local: false)
        life.stagedBytes = held.bytes
        var room = try remaining(life, root: root).room
        try room.reserve(held.bytes, at: root)
        try room.reserve(held.changes, at: root)
        return try await inFolder(life, root: root, room: room) { next in
            _ = try held.write(to: next, report: report)
        }
    }

    private static func link(_ manifest: CopyManifest, life: NextLife, in next: URL, root: URL) throws {
        for link in manifest.links ?? [] where life.covering(link.path) {
            var target = link.target
            if let old = manifest.dataRoot, let inside = NativeAgentWorkspaceRoot.relativePath(target, under: old) {
                target = inside.isEmpty ? root.path : root.path + "/" + inside
            }
            let path = next.appendingNativeRelativePath(link.path)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: target)
        }
    }
}
