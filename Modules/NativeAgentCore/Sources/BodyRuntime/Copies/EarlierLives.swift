import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `EarlierLives.swift` | The lives set aside when the agent went back, each whole and itself a place to go back to; past the newest two, and past the newest two old restore points the old list names and nobody pinned, the disk clean-up offers them to the Trash |

enum EarlierLives {
    static func folder(beside root: URL) -> URL {
        DataRootLives.earlier(beside: root)
    }

    static func name(at date: Date) -> String { CopyPlace.stamp(milliseconds: false).string(from: date) }

    static func id(_ name: String) -> String { "earlier-" + name }

    static func put(_ life: URL, away name: String, beside root: URL) throws {
        let folder = Self.folder(beside: root)
        let destination = folder.appendingPathComponent(name, isDirectory: true)
        guard try !CopyFiles.exists(destination), try CopyFiles.exists(life), try !CopyFiles.exists(life.appendingPathComponent(NextLife.marker)) else { return }
        if try !CopyFiles.exists(folder) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try CopyFiles.requireFolder(folder)
        try FileManager.default.moveItem(at: life, to: destination)
        try DurableFiles.syncDirectory(folder)
    }

    static func standing(beside root: URL) throws -> [LifeCopy] {
        let folder = Self.folder(beside: root)
        guard try CopyFiles.exists(folder) else { return [] }
        try CopyFiles.requireFolder(folder)
        let formatter = CopyPlace.stamp(milliseconds: false)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { url in
            guard let date = formatter.date(from: url.lastPathComponent), try CopyFiles.isFolder(url) else { return nil }
            return LifeCopy(id: id(url.lastPathComponent), at: date, form: .earlier, place: CopyPlace(folder: folder, cloud: false), url: url,
                            lifeID: try? CopyHistory.lifeID(in: url), earlierHistory: try? CopyHistory.read(in: url))
        }.sorted { $0.at > $1.at }
    }

    static func diskStorageOwner(dataRoot root: URL) -> DiskStorageOwner {
        DiskStorageOwner(id: "backups", plan: { try plan(root) }, reclaim: { saved in
            let fresh = try plan(root)
            return saved.candidates.sorted { $0.key < $1.key }.map { path, token in
                guard fresh.candidates[path] == token else {
                    return DiskStorageOwner.Outcome(relativePath: path, skippedReason: "it changed since it was offered; kept")
                }
                do {
                    try unsafe FileManager.default.trashItem(at: url(path, root: root), resultingItemURL: nil)
                    return DiskStorageOwner.Outcome(relativePath: path, sizeBytes: token.sizeBytes, skippedReason: nil)
                } catch { return DiskStorageOwner.Outcome(relativePath: path, skippedReason: "kept: \(error.localizedDescription)") }
            }
        })
    }

    private static func url(_ path: String, root: URL) -> URL {
        path.hasPrefix("backups/") ? root.appendingNativeRelativePath(path) : root.standardizedFileURL.deletingLastPathComponent().appendingNativeRelativePath(path)
    }

    private static func plan(_ root: URL) throws -> DiskStorageOwner.Plan {
        var plan = DiskStorageOwner.Plan(owner: "backups", roots: ["backups"], policy: """
            The newest two lives set aside when I went back, and the newest two old restore points, stay. Older ones move to the Trash when you say \
            so. Restore points that were pinned, or that the old list does not name, stay too. Copies in iCloud and copies you asked for are not \
            touched here.
            """, candidates: [:])
        var older = Array(try standing(beside: root).dropFirst(2))
        do { older += try olderPoints(root) } catch {
            plan.notes.append("Restore points kept: which of them are pinned is not known. \(error.localizedDescription)")
        }
        let prepared = try? NextLife.read(in: NextLife.folder(beside: root))?.copy
        for copy in older where copy.id != prepared {
            let path = copy.form == .point ? "backups/" + copy.id : copy.place.folder.lastPathComponent + "/" + copy.url.lastPathComponent
            do { plan.candidates[path] = try candidate(copy.url) } catch { plan.notes.append("\(path) kept: \(error.localizedDescription)") }
        }
        return plan
    }

    private static func olderPoints(_ root: URL) throws -> [LifeCopy] {
        let older = try CopyShelf.copies(in: .onThisMac(root)).filter { $0.form == .point && $0.trouble == nil }.dropFirst(2)
        guard !older.isEmpty, let bytes = try CopyFiles.smallFile(root.appendingPathComponent("backups/index.json"), limit: 16 * 1_048_576) else { return [] }
        guard case .array(let rows) = try JSONValue.parse(bytes) else { throw CopyFiles.error(422, "backups/index.json is not a list.") }
        let unfinished = try OldRestore.read(root)
        let bound = [unfinished?.targetID, unfinished?.safetyBackupID]
        let free = Set(rows.compactMap { row -> String? in
            guard let fields = row.objectValue, fields["pinned"] == nil || fields["pinned"] == .bool(false) else { return nil }
            return fields["id"]?.stringValue
        })
        return older.filter { free.contains($0.id) && !bound.contains($0.id) }
    }

    private static func candidate(_ folder: URL) throws -> DiskStorageOwner.Candidate {
        guard let info = try CopyFiles.entry(folder), let walk = FileManager.default.enumerator(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey]) else { throw CocoaError(.fileReadUnknown) }
        var bytes: Int64 = 0
        for case let file as URL in walk {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey])
            if values?.isRegularFile == true { bytes += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return DiskStorageOwner.Candidate(identity: "\(folder.lastPathComponent):" + CopyStamp.of(info), sizeBytes: bytes)
    }
}
