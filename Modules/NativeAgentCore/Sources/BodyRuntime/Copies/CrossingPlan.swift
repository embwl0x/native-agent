import Darwin
import Foundation
import MindCore
import NativeAgentShared
// Blueprint: | `CrossingPlan.swift` | The paths a restore will write, matching local drafts to staged pairs, and the room they need, charged where the download, staged life, database changes and scratch actually land |

struct CrossingPlan {
    private struct Volume {
        let path: URL
        var bytes: Int64 = 0
    }

    private var volumes: [dev_t: Volume] = [:]
    private var downloads: Set<URL> = []

    mutating func reserve(_ bytes: Int64, at path: URL) throws {
        guard let info = try CopyFiles.entry(path) else { throw CocoaError(.fileNoSuchFile) }
        var volume = volumes[info.st_dev] ?? Volume(path: path)
        volume.bytes = try Self.sum(volume.bytes, bytes)
        volumes[info.st_dev] = volume
    }

    static func sum(_ a: Int64, _ b: Int64) throws -> Int64 {
        guard a >= 0, b >= 0, a <= Int64.max - b else {
            throw CopyFiles.error(422, "The sizes in this copy don't add up.")
        }
        return a + b
    }

    mutating func download(_ url: URL) {
        downloads.insert(url)
    }

    func check() throws {
        var remaining = self
        for url in downloads where try !CloudFiles.isHere(url) {
            try CopyFiles.requireFile(url)
            guard let info = try CopyFiles.entry(url) else { throw CocoaError(.fileNoSuchFile) }
            try remaining.reserve(info.st_size, at: url.deletingLastPathComponent())
        }
        for volume in remaining.volumes.values {
            let path = URL(fileURLWithPath: volume.path.path, isDirectory: true)
            let values = try path.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeNameKey])
            let name = values.volumeName ?? path.lastPathComponent
            guard let free = values.volumeAvailableCapacityForImportantUsage else {
                throw CopyFiles.error(507, "I couldn't check how much space is free on \(name).")
            }
            let needed = try Self.sum(volume.bytes, volume.bytes / 20 + 256 * 1_048_576)
            if free < needed {
                let size = CopyWords.size
                throw CopyFiles.error(507, "I need about \(size(needed - max(0, free))) more on \(name) to go back (\(size(needed)) needed, \(size(free)) free).")
            }
        }
    }

    func failure(_ error: any Error) -> any Error {
        guard DiskRoom.full(error) else { return error }
        do { try check() } catch { return error }
        return CopyFiles.error(507, "I ran out of space while going back. I checked again and there's enough room now for the planned writes.")
    }

    static func bringDown(_ url: URL) async throws {
        guard try !CloudFiles.isHere(url) else { return }
        var plan = Self()
        plan.download(url)
        try plan.check()
        do { try await CloudFiles.bringDown(url) } catch { throw plan.failure(error) }
    }

    static let rewritten = [MemoryStorage.databaseRelativePath, "memory/memory.sqlite-wal", "clock/times.json",
                            "chat/sessions.json", "chat/archive/sessions.jsonl", "agents/peers.json", "agents/people.json", NextLife.marker]

    static func changes(in folder: URL) throws -> Int64 {
        try rewritten.reduce(0) { sum, path in
            try Self.sum(sum, CopyFiles.entry(folder.appendingNativeRelativePath(path))?.st_size ?? 0)
        }
    }

    struct Tree {
        private struct Item {
            let path: String
            let mode: mode_t
        }

        let root: URL
        private var items: [Item] = []
        private(set) var bytes: Int64 = 0
        private(set) var changes: Int64 = 0
        private(set) var left: [String] = []

        private(set) var carriedSelections: Set<String> = []

        init(root: URL, life: NextLife, local: Bool, staged: URL? = nil, planned: Set<String> = []) throws {
            self.root = root
            if local, life.covering(MacChatFiles.held) {
                for draft in try MacChatFiles.drafts(root, passingUnreadable: true) where draft.local != nil && draft.mimeType != ChatAttachmentTypeResolver.folderMIME {
                    try carry(draft, staged: staged, planned: planned)
                }
            }
            try visit("", life: life, local: local, taking: false)
        }

        private mutating func carry(_ draft: MacChatFiles.DraftFile, staged: URL?, planned: Set<String>) throws {
            let pair = try MacChatFiles.pair(draft.id, in: root, matching: draft)
            if pair.allSatisfy(planned.contains) { return }
            if let staged, try CopyFiles.exists(staged.appendingNativeRelativePath(MacChatFiles.held + "/" + draft.id)) {
                guard try MacChatFiles.pair(draft.id, in: staged, matching: draft) == pair,
                      try pair.allSatisfy({ path in
                          try CopyFiles.digest(root.appendingNativeRelativePath(path)) == CopyFiles.digest(staged.appendingNativeRelativePath(path))
                      }) else { throw CopyFiles.error(409, "The copy holds a different file for your draft’s \(draft.name).") }
                return
            }
            guard carriedSelections.insert(draft.id).inserted else { return }
            bytes = try CrossingPlan.sum(bytes, 8192)
            for path in pair {
                guard let info = try CopyFiles.entry(root.appendingNativeRelativePath(path)) else { throw CocoaError(.fileNoSuchFile) }
                items.append(Item(path: path, mode: info.st_mode))
                bytes = try CrossingPlan.sum(bytes, max(4096, info.st_size))
            }
        }

        private mutating func visit(_ path: String, life: NextLife, local: Bool, taking: Bool) throws {
            try Task.checkCancellation()
            let url = root.appendingNativeRelativePath(path)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            if !local, !path.isEmpty, LifeCapture.isExtra(path), CopyLaw.canBeMadeAgain(url.lastPathComponent, holding: Set(names)) { return }
            if taking {
                guard let info = try CopyFiles.entry(url) else { throw CocoaError(.fileNoSuchFile) }
                items.append(Item(path: path, mode: info.st_mode))
                bytes = try CrossingPlan.sum(bytes, 4096)
            }
            for name in names.sorted() {
                let child = path.isEmpty ? name : path + "/" + name
                guard child != "life-id", CopyLaw.standing(of: child) != .rebuilt else { continue }
                let covered = life.covering(child)
                if !local && !covered { continue }
                if local, covered, child == MacChatFiles.held { continue }
                do {
                    guard let info = try CopyFiles.entry(url.appendingPathComponent(name)) else { continue }
                    let type = info.st_mode & S_IFMT
                    let take = local ? taking || (!covered && !life.holdsCovered(child)) : covered
                    if type == S_IFDIR {
                        try visit(child, life: life, local: local, taking: take)
                    } else if take && (type == S_IFREG || type == S_IFLNK) {
                        items.append(Item(path: child, mode: info.st_mode))
                        bytes = try CrossingPlan.sum(bytes, max(4096, info.st_size))
                        if CrossingPlan.rewritten.contains(child) { changes = try CrossingPlan.sum(changes, info.st_size) }
                    }
                } catch where local && CopyLaw.mayStayBehind(child) && !DiskRoom.full(error) && !(error is CancellationError) {
                    left.append(child)
                }
            }
        }

        func write(to next: URL, report: GoingBack.Report? = nil) throws -> [String] {
            var skipped = left
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                let path = item.path
                do {
                    let source = root.appendingNativeRelativePath(path)
                    let destination = next.appendingNativeRelativePath(path)
                    var folder = next
                    for name in path.split(separator: "/").dropLast() {
                        folder.appendPathComponent(String(name), isDirectory: true)
                        if try CopyFiles.exists(folder) { try CopyFiles.requireFolder(folder) }
                        else { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
                    }
                    if item.mode & S_IFMT == S_IFDIR {
                        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false,
                            attributes: [.posixPermissions: Int(item.mode & 0o777 | 0o700)])
                    } else {
                        guard let current = try CopyFiles.entry(source), current.st_mode & S_IFMT == item.mode & S_IFMT else {
                            throw CopyFiles.error(409, "\(path) changed while I was preparing it.")
                        }
                        try FileManager.default.copyItem(at: source, to: destination)
                    }
                } catch where CopyLaw.mayStayBehind(path) && !DiskRoom.full(error) {
                    skipped.append(path)
                }
                if index.isMultiple(of: 200) {
                    report?(.init(words: "Putting it together", done: Int64(index), total: Int64(items.count)))
                }
            }
            return skipped
        }
    }
}
