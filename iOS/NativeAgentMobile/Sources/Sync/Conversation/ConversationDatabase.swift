import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `ConversationDatabase.swift` | The app prepares its three connections and first saved page off main and closes every connection before replacing or retiring a store, clearing retired folders on the same actor |

actor ConversationDatabase {
    static let shared = ConversationDatabase()

    struct Opening: Sendable {
        let hold: PhoneHand.Hold
        let near: ZoneStore
        let reader: ConversationReader
        let index: ConversationReader.Index
        let drawn: [ZoneDevice.Drawn]
        let first: (String, ConversationReader.Pages)?
        let place: Data?
        let now: ZoneNow?
    }

    private var connections: [ZoneStore] = []

    func open(_ secret: Data?, selected: String?, count: Int, application: UIApplication) throws -> Opening? {
        try Task.checkCancellation()
        let time = BackgroundTime("NativeAgent opening", application: application)
        defer { time.end() }
        guard time.active else { throw CancellationError() }
        let root = try ConversationHold.folder()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let held: PhoneHand.Hold? = try ConversationHold.claim(root, preparing: true) { claim in
            try Task.checkCancellation()
            guard time.active else { throw CancellationError() }
            try claim.truncate(atOffset: 0)
            for connection in connections { connection.close() }
            connections = []
            guard let secret, secret.count == 32 else {
                Self.retire(in: root, for: nil, databases: true)
                return nil
            }
            let zone = ZoneName.zone(pairing: secret)
            let url = root.appending(path: zone + ".sqlite")
            let protect: @Sendable () throws -> @Sendable () -> Void = { try BackgroundTime.writing(application) }
            let store: ZoneStore
            do { store = try ZoneStore(url, protectWrite: protect) }
            catch {
                guard ZoneStore.isDamaged(error) else { throw error }
                try Self.moveAside(url, database: true)
                store = try ZoneStore(url, protectWrite: protect)
            }
            if try store.note("since") == nil { try store.setNote("since", String(Date().timeIntervalSince1970)) }
            connections = [store]
            try Task.checkCancellation()
            guard time.active else { throw CancellationError() }
            Self.retire(in: root, for: zone, databases: true)
            try claim.write(contentsOf: ConversationHold.identity(url))
            return PhoneHand.Hold(secret: secret, zone: zone, store: store)
        }
        try Task.checkCancellation()
        Self.retire(in: ConversationFiles.root, for: held?.zone, databases: false)
        guard let held else { return nil }
        let store = held.store
        let near = try store.connection(), reading = try store.connection()
        connections += [near, reading]
        let place = try store.place
        let index = ConversationReader.index(in: near, secret: held.secret)
        let first = (selected ?? index.navigation?.anchor?.cleanSessionId).map { session in
            (session, ConversationReader.pages(session, last: count, around: nil, in: near, secret: held.secret))
        }
        return try Opening(hold: held, near: near, reader: ConversationReader(store: reading, secret: held.secret),
                           index: index, drawn: near.drawn(), first: first, place: place, now: try? PhoneHand.now(held))
    }

    private static let retiredPrefix = ".retired-"

    private static func retire(in root: URL, for zone: String?, databases: Bool) {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return }
        catch { return NSLog("[ConversationHold] retirement failed: %@", error.localizedDescription) }
        for file in files {
            let leaf = file.lastPathComponent
            if leaf.hasPrefix(retiredPrefix), UUID(uuidString: String(leaf.dropFirst(retiredPrefix.count))) != nil {
                do {
                    if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { removeRetired(file) }
                } catch { NSLog("[ConversationHold] could not inspect retired folder: %@", error.localizedDescription) }
                continue
            }
            guard let zone, leaf.hasPrefix(ZoneName.zonePrefix), !databases || file.pathExtension == "sqlite" else { continue }
            let name = databases ? file.deletingPathExtension().lastPathComponent : leaf
            guard name != zone else { continue }
            do { try moveAside(file, database: databases) }
            catch { NSLog("[ConversationHold] an old conversation could not be retired: %@", error.localizedDescription) }
        }
    }

    private static func removeRetired(_ folder: URL) {
        do { try FileManager.default.removeItem(at: folder) }
        catch { NSLog("[ConversationHold] could not remove retired folder: %@", error.localizedDescription) }
    }

    private static func moveAside(_ url: URL, database: Bool) throws {
        let files = FileManager.default
        let retired = url.deletingLastPathComponent().appending(path: retiredPrefix + UUID().uuidString)
        try files.createDirectory(at: retired, withIntermediateDirectories: false)
        defer { removeRetired(retired) }
        for suffix in database ? ["", "-wal", "-shm"] : [""] {
            let path = url.path + suffix
            if files.fileExists(atPath: path) {
                try files.moveItem(atPath: path, toPath: retired.appending(path: url.lastPathComponent + suffix).path)
            }
        }
    }
}
