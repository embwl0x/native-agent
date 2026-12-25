import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyPlace+Adoption.swift` | The copies made before each root had a folder: read once, each judged by its own manifest, and moved into this root's folder only with every copy it leans on or that leans on it |

extension CopyPlace {
    static func adoptEarlierCopies(into own: CopyPlace, root: URL) throws {
        guard var home = try CopyHome.read(root), try DataRootLife.current(in: root) == DataRootLife.first else { return }
        let old = CopyPlace(folder: own.folder.deletingLastPathComponent(), cloud: true)
        let loose = try CopyShelf.copies(in: old)
        guard !loose.isEmpty else { return }
        let conversations = try Self.conversations(in: root)
        var notMine = Set(home.notMine ?? [])
        var staying = notMine
        for copy in loose where !notMine.contains(copy.id) {
            try Task.checkCancellation()
            do {
                if try holdsThisLife(CopyShelf.manifest(in: copy.url), conversations: conversations) { continue }
                notMine.insert(copy.id)
            } catch is CancellationError { throw CancellationError() } catch {
                nativeLog("[copies] %@ stays where it is; it could not be read: %@", copy.id, error.localizedDescription)
            }
            staying.insert(copy.id)
        }
        if notMine != Set(home.notMine ?? []) {
            home.notMine = notMine.sorted()
            try home.save(root)
        }
        if let unknown = loose.first(where: { $0.form == .packed && $0.receipt == nil }) {
            nativeLog("[copies] the earlier copies stay where they are: what %@ needs is not known", unknown.id)
            return
        }
        var known = -1
        while staying.count > known {
            known = staying.count
            for copy in loose where !staying.isDisjoint(with: copy.parts) { staying.formUnion(copy.parts) }
        }
        for copy in loose.reversed() where !staying.contains(copy.id) {
            let destination = own.folder.appendingPathComponent(copy.id, isDirectory: true)
            guard try !CopyFiles.exists(destination) else { continue }
            try FileManager.default.moveItem(at: copy.url, to: destination)
        }
    }

    fileprivate static func holdsThisLife(_ manifest: CopyManifest, conversations: Set<String>) -> Bool {
        guard DataRootLife.life(of: manifest.lifeID) == DataRootLife.first else { return false }
        let held = Set(manifest.files.compactMap { CopySummary.conversation(in: $0.path) })
        return !held.isEmpty && held.intersection(conversations).count * 2 >= held.count
    }

    fileprivate static func conversations(in root: URL) throws -> Set<String> {
        var ids: Set<String> = []
        for folder in ["chat/messages", "chat/archive/messages"] {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            guard try CopyFiles.exists(url) else { continue }
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                if let id = CopySummary.conversation(in: folder + "/" + name) { ids.insert(id) }
            }
        }
        return ids
    }
}

extension LifeCopy {
    func isOwn(_ root: URL, manifest: CopyManifest?) throws -> Bool {
        if try !place.cloud || place == CopyPlace.own(root) { return true }
        guard place.folder == CopyPlace.cloudParent(), let manifest,
              try DataRootLife.current(in: root) == DataRootLife.first,
              try CopyHome.read(root)?.notMine?.contains(url.lastPathComponent) != true else { return false }
        return try CopyPlace.holdsThisLife(manifest, conversations: CopyPlace.conversations(in: root))
    }
}
