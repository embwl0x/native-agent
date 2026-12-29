import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `CopyShelf.swift` | The one reader: every copy of this agent with the newest first, the other Macs' folders under their own names, and the older forms that still load |

public struct CopyShelf: Sendable {
    public struct Folder: Identifiable, Sendable {
        public let id: String
        public let agent: String?
        public let mac: String?
        public let copies: [LifeCopy]
    }

    let runningLife: String?
    public let driveIsOn: Bool
    public let mine: [LifeCopy]
    public let others: [Folder]
    public let troubles: [String]

    public static func read(_ root: URL) -> CopyShelf {
        var troubles: [String] = []
        func reading<Value>(_ empty: Value, _ body: () throws -> Value) -> Value {
            do { return try body() } catch {
                troubles.append(error.localizedDescription)
                return empty
            }
        }
        let on = CopyPlace.driveIsOn()
        let own: CopyPlace? = reading(nil) { try CopyPlace.own(root) }
        var mine: [LifeCopy] = reading([]) { try copies(in: .onThisMac(root)) } + reading([]) { try EarlierLives.standing(beside: root) }
        if on, let own { mine += reading([]) { try copies(in: own) } }
        let others = on ? folders(besides: own, troubles: &troubles) : []
        return CopyShelf(runningLife: try? CopyHistory.lifeID(in: root), driveIsOn: on,
                         mine: mine.sorted { $0.at > $1.at }, others: others, troubles: troubles)
    }

    public func copy(_ id: String) -> LifeCopy? {
        if let own = mine.first(where: { $0.id == id }) { return own }
        let foreign = others.flatMap(\.copies)
        if let chosen = foreign.first(where: { $0.id == id }) { return chosen }
        guard troubles.isEmpty, CopyPlace.isCopyFolderName(id) else { return nil }
        let matching = foreign.filter { $0.url.lastPathComponent == id }
        guard matching.count == 1, var copy = matching.first else { return nil }
        copy.id = id
        return copy
    }

    struct Newest: Sendable {
        let copy: LifeCopy?
        let standing: CopyStanding?
        let unsound: [String]

        var words: String {
            guard let copy, let standing else { return unsound.isEmpty ? "no copy off this Mac yet" : "no copy off this Mac I can use: " + unsound.joined(separator: "; ") }
            return "newest copy \(copy.id), " + standing.evidence
                + (unsound.isEmpty ? "" : "; newer ones I cannot use: " + unsound.prefix(3).joined(separator: "; "))
        }
    }

    static func newest(in place: CopyPlace) throws -> Newest {
        var unsound: [String] = []
        for folder in try CopyPlace.dated(place.entries()).sorted(by: { $0.date > $1.date }) {
            let copy = read(folder.url, at: folder.date, in: place)
            if copy.summary?.emptyHistory == true { continue }
            let answer = standing(of: copy)
            if answer.isSound || answer.isUnknown { return Newest(copy: copy, standing: answer, unsound: unsound) }
            unsound.append("\(copy.id) \(answer.words)")
        }
        return Newest(copy: nil, standing: nil, unsound: unsound)
    }

    static func newestOffThisMac(_ root: URL) throws -> Newest? {
        guard CopyPlace.driveIsOn() else { return nil }
        guard let own = try CopyPlace.own(root) else { return Newest(copy: nil, standing: nil, unsound: []) }
        return try newest(in: own)
    }

    private static func folders(besides own: CopyPlace?, troubles: inout [String]) -> [Folder] {
        let parent = CopyPlace.cloudParent()
        var folders: [Folder] = []
        func folder(_ id: String, _ copies: [LifeCopy], _ about: CopyAbout? = nil) -> Folder {
            return Folder(id: id, agent: about?.agent, mac: about?.mac, copies: copies.map { item in
                var copy = item
                copy.id = StableHash.sha256UUID(utf8: id + "/" + item.id).uuidString.lowercased()
                return copy
            })
        }
        let children: [URL]
        do {
            guard try CopyFiles.exists(parent) else { return [] }
            try CopyFiles.requireFolder(parent)
            children = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        } catch {
            troubles.append(error.localizedDescription)
            return []
        }
        var loose: [LifeCopy] = []
        for url in children where url.lastPathComponent != own?.folder.lastPathComponent {
            do {
                guard try CopyFiles.isFolder(url) else { continue }
                if let date = CopyPlace.date(ofFolder: url.lastPathComponent) {
                    loose.append(read(url, at: date, in: CopyPlace(folder: parent, cloud: true)))
                    continue
                }
                guard try CopyFiles.exists(url.appendingPathComponent(CopyAbout.filename)) else { continue }
                let about = try? CopyAbout.read(url)
                let standing = try copies(in: CopyPlace(folder: url, cloud: true))
                guard !standing.isEmpty else { continue }
                folders.append(folder(url.lastPathComponent, standing, about))
            } catch { troubles.append(url.lastPathComponent + ": " + error.localizedDescription) }
        }
        if !loose.isEmpty { folders.append(folder("", loose.sorted { $0.at > $1.at })) }
        return folders.sorted { ($0.copies.first?.at ?? .distantPast) > ($1.copies.first?.at ?? .distantPast) }
    }

    static func copies(in place: CopyPlace) throws -> [LifeCopy] {
        let entries = try place.entries()
        let dated = try CopyPlace.dated(entries)
        if place.cloud { return dated.sorted { $0.date > $1.date }.map { read($0.url, at: $0.date, in: place) } }
        var found = dated.map { read($0.url, at: $0.date, in: place) }
        for url in entries {
            let name = url.lastPathComponent
            guard UUID(uuidString: name)?.uuidString.lowercased() == name, try CopyFiles.isFolder(url) else { continue }
            found.append(point(url, in: place))
        }
        return found.sorted { $0.at > $1.at }
    }

    private static func read(_ url: URL, at date: Date, in place: CopyPlace) -> LifeCopy {
        var copy = LifeCopy(id: url.lastPathComponent, at: date, form: .packed, place: place, url: url)
        do {
            let hasArchive = try CopyFiles.exists(url.appendingPathComponent(CopyReceipt.archiveName))
            if !hasArchive, try CopyFiles.exists(url.appendingPathComponent(CopyManifest.filename)) {
                copy = LifeCopy(id: copy.id, at: date, form: .folder, place: place, url: url)
                copy.summary = try summary(in: url)
            } else {
                let record = url.appendingPathComponent(CopyReceipt.filename)
                guard try CopyFiles.exists(record) else {
                    copy.trouble = "it has no record, so it was never finished"
                    return copy
                }
                guard hasArchive else {
                    copy.trouble = "its archive is missing"
                    return copy
                }
                copy.receipt = try receipt(in: url)
                copy.summary = copy.receipt?.summary
            }
        } catch { copy.trouble = error.localizedDescription }
        return copy
    }

    private static func point(_ url: URL, in place: CopyPlace) -> LifeCopy {
        do {
            let held = try heldManifest(in: url)
            var copy = LifeCopy(id: url.lastPathComponent, at: NativeTimestampFormat.parseISO8601(held.createdAt) ?? .distantPast,
                form: .point, place: place, url: url)
            copy.summary = held.summary
            copy.covers = held.copied
            copy.lifeID = held.lifeID
            return copy
        } catch {
            var copy = LifeCopy(id: url.lastPathComponent, at: .distantPast, form: .point, place: place, url: url)
            copy.trouble = error.localizedDescription
            return copy
        }
    }

    static func receipt(in folder: URL) throws -> CopyReceipt? {
        let url = folder.appendingPathComponent(CopyReceipt.filename)
        guard try CopyFiles.exists(url), try CopyFiles.exists(folder.appendingPathComponent(CopyReceipt.archiveName)) else { return nil }
        guard try CloudFiles.isHere(url) else {
            CloudFiles.ask(for: url)
            return nil
        }
        guard let bytes = try CopyFiles.smallFile(url, limit: CopyReceipt.byteLimit) else { return nil }
        let receipt: CopyReceipt
        do { receipt = try JSONDecoder().decode(CopyReceipt.self, from: bytes) } catch { throw CopyFiles.error(422, "its record is damaged") }
        guard UUID(uuidString: receipt.snapshot) != nil, receipt.sizeBytes > 0,
              [receipt.manifestSHA256, receipt.identitySHA256, receipt.archiveSHA256].allSatisfy(CopyFiles.isValidSHA256),
              (receipt.packs ?? []).allSatisfy(CopyPlace.isCopyFolderName) else { throw CopyFiles.error(422, "its record is damaged") }
        return receipt
    }

    static func manifest(in folder: URL) throws -> CopyManifest {
        if let receipt = try Self.receipt(in: folder) {
            return try CopyArchive.manifest(in: folder.appendingPathComponent(CopyReceipt.archiveName), receipt: receipt)
        }
        let url = folder.appendingPathComponent(CopyManifest.filename)
        guard let bytes = try CopyFiles.smallFile(url, limit: CopyManifest.byteLimit) else {
            throw CopyFiles.error(404, "its list of files is not on this Mac")
        }
        return try CopyManifest.decode(bytes)
    }

    private struct Held: Sendable {
        let generation: PhysiologySelfWriteRegistry.FileGeneration
        let createdAt: String
        let lifeID: String
        let copied: [String]
        let summary: CopySummary
    }

    private static let manifests = Mutex<[String: Held]>([:])

    private static func heldManifest(in folder: URL) throws -> Held {
        let url = folder.appendingPathComponent(CopyManifest.filename)
        guard let info = try CopyFiles.entry(url) else { throw CopyFiles.error(404, "its list of files is gone") }
        let generation = PhysiologySelfWriteRegistry.FileGeneration.from(info)
        if let known = manifests.withLock({ $0[url.path] }), known.generation == generation { return known }
        let manifest = try Self.manifest(in: folder)
        let held = Held(generation: generation, createdAt: manifest.createdAt, lifeID: DataRootLife.life(of: manifest.lifeID),
                        copied: manifest.copied, summary: CopySummary(manifest: manifest))
        manifests.withLock { $0[url.path] = held }
        return held
    }

    private static func summary(in folder: URL) throws -> CopySummary? {
        let url = folder.appendingPathComponent(CopyManifest.filename)
        guard try CloudFiles.isHere(url) else {
            CloudFiles.ask(for: url)
            return nil
        }
        return try heldManifest(in: folder).summary
    }
}
