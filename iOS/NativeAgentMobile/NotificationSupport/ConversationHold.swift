import Foundation
import NativeAgentShared
// Blueprint: | `ConversationHold.swift` | The one conversation store the app and its notification extension share, and the read both make after its place; while more than a page is missing, the newest rows of the main conversation come by name first and the place stays where it was |

enum ConversationHold {
    struct News: Sendable {
        var began: Data?
        var place: Data?
        var sessions: Set<String> = []
        var deleted: Set<String> = []
        var pages: Set<String> = []
        var isEverywhere = false
        var hasIndex = false
        var hasLetters = false
        var hasNow = false
        var latestFromMac: ZoneThing?
        var isAnew = false

        var isEmpty: Bool { sessions.isEmpty && pages.isEmpty && !isEverywhere && !hasIndex && !hasLetters && !hasNow && !isAnew }

        init(_ read: ZoneRead, from start: Data?, isAnew: Bool = false) {
            began = start
            place = read.place ?? start
            self.isAnew = isAnew
            deleted = Set(read.deleted)
            pages = Set(read.deleted.filter(ZoneName.isPage))
            isEverywhere = pages.count < read.deleted.count
            for thing in read.changed {
                if thing.pen == .agent, let at = thing.saved?.at, at > (latestFromMac?.saved?.at ?? .distantPast) {
                    latestFromMac = thing
                }
                switch thing.kind {
                case .message: if let session = thing.session { sessions.insert(session) }
                case .conversation, .order: hasIndex = true
                case .letter: hasLetters = true
                case .now: hasNow = true
                case .page: pages.insert(thing.name)
                case .device, .file: break
                }
            }
        }
    }

    private static func folder() throws -> URL {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentNotificationGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return root.appending(path: "conversation", directoryHint: .isDirectory)
    }

    static func store(_ zone: String) throws -> ZoneStore {
        let url = try folder().appending(path: zone + ".sqlite")
        do { return try ZoneStore(url) }
        catch {
            guard ZoneStore.isDamaged(error) else { throw error }
            remove(url)
            return try ZoneStore(url)
        }
    }

    static func forget(allBut zone: String) throws {
        for file in try FileManager.default.contentsOfDirectory(at: folder(), includingPropertiesForKeys: nil)
        where file.pathExtension == "sqlite" && file.lastPathComponent != zone + ".sqlite" { remove(file) }
    }

    private static func remove(_ url: URL) {
        for part in ["-wal", "-shm", ""] { try? FileManager.default.removeItem(atPath: url.path + part) }
    }

    @concurrent
    static func read(_ zone: String, into store: ZoneStore, through transport: CloudKitDeviceTransport, pages: Int = .max,
                     each: (@Sendable (News) async -> Void)? = nil) async throws {
        var left = pages
        while left > 0 {
            try Task.checkCancellation()
            let isWhole = try store.isWhole
            if !isWhole, let news = try await readNewest(zone, into: store, through: transport) { await each?(news) }
            let place = try store.place
            do {
                let page = try await transport.readZone(zone, after: place)
                left -= 1
                if isWhole, page.more, let news = try await readNewest(zone, into: store, through: transport) { await each?(news) }
                guard try store.keep(page.light, from: place) else { continue }
                await each?(News(page, from: place, isAnew: place == nil || !isWhole && !page.more))
                if !page.more { return }
            } catch ZoneFailure.placeExpired {
                guard place != nil else { throw ZoneFailure.placeExpired }
                try store.forgetPlace()
            }
        }
    }

    private static func readNewest(_ zone: String, into store: ZoneStore, through transport: CloudKitDeviceTransport) async throws -> News? {
        let place = try store.place
        var read = try await transport.readZone(zone, named: [ZoneName.order, ZoneName.newest])
        read.changed = try read.changed.filter { try store.thing($0.name)?.seal != $0.seal }
        var names: Set<String> = []
        for thing in read.changed {
            if thing.name == ZoneName.newest { names.formUnion((try? thing.read(ZoneNewest.self))?.names ?? []) }
            else if let ours = try? thing.read(ZoneOrder.self).anchor?.cleanSessionId { names.insert(ZoneName.conversation(ours)) }
        }
        let rows = try await names.isEmpty ? ZoneRead() : transport.readZone(zone, named: Array(names))
        read.changed += rows.changed
        read.deleted = try (read.deleted + rows.deleted).filter { try store.thing($0) != nil }
        guard try store.keep(read.light, from: place) else { return nil }
        return News(read, from: place)
    }

    static func readForAlert(pairing: String) async throws {
        guard let container = Bundle.main.object(forInfoDictionaryKey: "NativeAgentICloudContainerID") as? String else { return }
        let zone = ZoneName.zone(fingerprint: pairing)
        let held = try store(zone)
        guard try held.place != nil, try !held.isReadingAnew else { return }
        let transport = try DeviceSyncTransportResolver.makeCloudKitTransport(role: .ios, containerIdentifier: container)
        try await read(zone, into: held, through: transport, pages: 4)
    }
}
