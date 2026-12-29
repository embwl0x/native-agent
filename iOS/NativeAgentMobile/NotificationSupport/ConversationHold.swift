import Darwin
import Foundation
import NativeAgentShared
// Blueprint: | `ConversationHold.swift` | The app marks the prepared conversation under an exclusive claim. An alert borrows it through close, fetches one page and checks both file and place on return |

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

        let isEmpty: Bool

        init(_ read: ZoneRead, from start: Data?, isAnew: Bool = false) {
            isEmpty = read.changed.isEmpty && read.deleted.isEmpty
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

    static func folder() throws -> URL {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentNotificationGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return root.appending(path: "conversation", directoryHint: .isDirectory)
    }

    static func claim<T>(_ root: URL, preparing: Bool, _ work: (FileHandle) throws -> T) throws -> T {
        let flags = preparing ? O_CREAT | O_RDWR | O_EXLOCK : O_RDONLY | O_SHLOCK | O_NONBLOCK
        let fd = Darwin.open(root.appending(path: ".prepared").path, flags, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        defer { close(fd) }
        return try work(handle)
    }

    static func identity(_ url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let inode = attributes[.systemFileNumber] as? NSNumber, let date = attributes[.creationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return Data("\(build)/\(url.lastPathComponent)/\(inode)/\(date.timeIntervalSince1970)".utf8)
    }

    private static func borrow<T>(_ zone: String, _ work: (ZoneStore, Data) throws -> T) throws -> T {
        try Task.checkCancellation()
        let root = try folder(), url = root.appending(path: zone + ".sqlite")
        return try claim(root, preparing: false) { claim in
            let id = try identity(url)
            guard try claim.read(upToCount: id.count + 1) == id else { throw CancellationError() }
            let store = try ZoneStore(borrowing: url)
            defer { store.close() }
            return try work(store, id)
        }
    }

    static func newestSeals(_ store: ZoneStore) throws -> [String: String] {
        var seals: [String: String] = [:]
        for name in [ZoneName.order, ZoneName.newest] { seals[name] = try store.thing(name)?.seal }
        return seals
    }

    static func newestRows(_ zone: String, through transport: CloudKitDeviceTransport, seals: [String: String]) async throws -> ZoneRead {
        try Task.checkCancellation()
        var read = try await transport.readZone(zone, named: [ZoneName.order, ZoneName.newest])
        try Task.checkCancellation()
        read.changed.removeAll { seals[$0.name] == $0.seal }
        var names: Set<String> = []
        for thing in read.changed {
            if thing.name == ZoneName.newest { names.formUnion((try? thing.read(ZoneNewest.self))?.names ?? []) }
            else if let ours = try? thing.read(ZoneOrder.self).anchor?.cleanSessionId { names.insert(ZoneName.conversation(ours)) }
        }
        let rows = try await names.isEmpty ? ZoneRead() : transport.readZone(zone, named: Array(names))
        try Task.checkCancellation()
        read.changed += rows.changed
        read.deleted += rows.deleted
        return read
    }

    static func readForAlert(pairing: String) async throws {
        guard let container = Bundle.main.object(forInfoDictionaryKey: "NativeAgentICloudContainerID") as? String else { return }
        let zone = ZoneName.zone(fingerprint: pairing)
        let (id, start, seals) = try borrow(zone) { store, id in
            guard let start = try store.place, try !store.isReadingAnew else { throw CancellationError() }
            return (id, start, try newestSeals(store))
        }
        let transport = try DeviceSyncTransportResolver.makeCloudKitTransport(role: .ios, containerIdentifier: container)
        let page = try await transport.readZone(zone, after: start)
        try Task.checkCancellation()
        let newest = try await page.more ? newestRows(zone, through: transport, seals: seals) : ZoneRead()
        var combined = page
        if !newest.changed.isEmpty || !newest.deleted.isEmpty {
            let names = Set(newest.changed.map(\.name) + newest.deleted)
            combined.changed.removeAll { names.contains($0.name) }
            combined.deleted.removeAll { names.contains($0) }
            combined.changed += newest.changed
            combined.deleted += newest.deleted
        }
        let light = combined.light
        let known = try borrow(zone) { store, current in
            guard current == id, try store.keep(light, from: start) else { throw CancellationError() }
            return try store.letters(pen: .agent).compactMap { try? $0.read(ZoneLetter.self) }
                .flatMap { KnownWord.words(in: $0.message) ?? [] }
        }
        await KnownAlerts.withdraw(known)
    }
}
