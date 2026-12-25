import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ZoneHand+Held.swift` | What this Mac holds of a phone's messages, settled with the zone: once per road every take that was only prepared is compared with the record there, and a message's end is written for the pairing it came from, before its held copy goes |

extension ZoneHand {
    func settleHeld(_ road: Road) async throws {
        let root = sync.dataRoot, secret = road.secret
        let held = try await sync.storage.perform { try iCloudBridge.takenMessages(under: secret, dataRoot: root) }
        for var taken in held where !taken.isOurs {
            guard let name = taken.name, let session = taken.message.sessionID, !taking.contains(name) else { continue }
            let id = taken.message.id
            guard let now = try await road.transport.zoneThing(name, in: road.zone), now.pen == .agent, now.isSealed(with: secret),
                  let body = try? now.read(ZoneMessage.self), body.ending == nil else {
                try road.store.noteLaid([], removed: names(of: name, road.store.laid(name)?.laid.extra), in: session)
                try await sync.storage.perform { try iCloudBridge.dropTaken(id, under: secret, dataRoot: root) }
                continue
            }
            if try road.store.laid(name) == nil {
                try road.store.noteLaid([.init(name: name, digest: digest(of: body), ordinal: body.place, extra: body)], in: session)
            }
            taken.isOurs = true
            try await sync.storage.perform { [taken] in try iCloudBridge.keepTaken(taken, under: secret, dataRoot: root) }
            try road.store.remove([name])
            await sync.bridge.answer(taken, under: secret)
        }
        isHeldKnown = self.road === road
    }

    func finished(_ message: BridgeMessage, under secret: Data) throws {
        live[message.id]?.hasEnded = true
        let zone = ZoneName.zone(pairing: secret), url = storeURL(zone)
        let store: ZoneStore
        if let road, road.zone == zone { store = road.store }
        else if FileManager.default.fileExists(atPath: url.path) { store = try ZoneStore(url) }
        else { return }
        guard let known = try store.laid(message: message.id), let session = known.session else { return }
        let finished = known.laid.extra?.times.finished ?? Date()
        var laid = known.laid
        if laid.extra?.ending == nil, laid.extra?.joined == nil { laid.extra?.sent = nil }
        laid.extra?.times.finished = finished
        laid.digest = ZoneStore.Laid.owed
        try store.noteLaid([laid], in: session)
        guard road?.zone == zone else { return }
        changed(session: session)
        wake("read")
    }
}
