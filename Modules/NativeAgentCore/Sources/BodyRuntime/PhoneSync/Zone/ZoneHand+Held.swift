import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ZoneHand+Held.swift` | What this Mac holds of a phone's messages, settled with the zone: one order for waiting, prepared and owned messages, released at registration, and a message's end is written for the pairing it came from, before its held copy goes |

extension ZoneHand {
    struct Arrival {
        let id: String
        let session: String
        let at: Date
        let control: Bool
        let key = UUID().uuidString
        var registered = false
        var device: String?
        var waits: Bool?
        var passed = false

        init(_ message: BridgeMessage, at: Date) {
            id = message.id
            session = message.sessionID ?? message.id
            self.at = at
            control = UserMessageIntentSignals.isControlHandoff(message.text)
        }
    }

    func takeWhatWaits(_ road: Road) async throws {
        let root = sync.dataRoot, secret = road.secret
        var held: [String: TakenPhoneMessage] = [:]
        if !isHeldKnown {
            let saved = try await sync.storage.perform { try iCloudBridge.takenMessages(under: secret, dataRoot: root) }
            guard self.road === road else { return }
            held = Dictionary(uniqueKeysWithValues: saved.map { ($0.message.id, $0) })
        }
        var pending: [String: Arrival] = [:]
        for taken in held.values {
            let at = try road.store.laid(message: taken.message.id)?.laid.extra?.times.pressed
            pending[taken.message.id] = Arrival(taken.message, at: at ?? taken.message.timestamp)
        }
        for thing in try road.store.things(.message, pen: .user) {
            guard let body = try? thing.read(ZoneMessage.self), let sent = body.sent, let session = thing.session,
                  sent.sessionID == session, ZoneName.message(sent.id, in: session) == thing.name else { continue }
            pending[sent.id] = Arrival(sent, at: body.times.pressed ?? thing.at)
        }
        for arrival in arrivals {
            pending[arrival.id] = nil
            if !arrival.registered { wake(arrival.key) }
        }
        if !pending.isEmpty {
            let kept = try road.store.note("arrivals"), saved = kept.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
            if kept != nil, saved.isEmpty { nativeLog("[zone] the saved order of arrivals could not be read; it follows when each was sent.") }
            var new = saved.compactMap { pending.removeValue(forKey: $0) }
            new += pending.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
            let order = arrivals.map(\.id) + new.map(\.id)
            if order != saved { try road.store.setNote("arrivals", ZoneThing.text(order)) }
            arrivals += new
            for arrival in new {
                let taken = held[arrival.id]
                Task { await take(arrival, held: taken, road) }
            }
        }
        isHeldKnown = true
        messagesChanged = false
    }

    func admissionChanged() {
        for arrival in arrivals where !arrival.registered && isFirst(arrival) { wake(arrival.key) }
    }

    func isFirst(_ arrival: Arrival) -> Bool {
        arrival.control || arrivals.contains { $0.key == arrival.key && $0.passed } || arrivals.first { !$0.control && !$0.registered && $0.session == arrival.session }?.key == arrival.key
    }

    func sorts(_ arrival: Arrival, waits: Bool) {
        guard let index = arrivals.firstIndex(where: { $0.key == arrival.key }), arrivals[index].waits != waits else { return }
        arrivals[index].waits = waits
        if waits { for other in arrivals where other.session == arrival.session && other.waits == false && !other.registered { wake(other.key) } }
    }

    func passes(_ arrival: Arrival) -> Bool {
        guard let index = arrivals.firstIndex(where: { $0.key == arrival.key }),
              arrivals[..<index].allSatisfy({ $0.control || $0.registered || $0.session != arrival.session || $0.waits == true }) else { return false }
        arrivals[index].passed = true
        return true
    }

    func registered(_ id: String) {
        guard let index = arrivals.firstIndex(where: { $0.id == id }), !arrivals[index].registered else { return }
        arrivals[index].registered = true
        admissionChanged()
    }

    func finished(_ message: BridgeMessage, under secret: Data) throws {
        live[message.id]?.hasEnded = true
        let zone = ZoneName.zone(pairing: secret), url = storeURL(zone)
        let store: ZoneStore
        if let road, road.zone == zone { store = road.store }
        else if FileManager.default.fileExists(atPath: url.path) { store = try ZoneStore(url) }
        else { return }
        guard let known = try store.laid(message: message.id), let session = known.session else { return }
        guard known.laid.extra?.times.finished == nil else { return }
        var laid = known.laid
        var extra = laid.extra ?? ZoneMessage()
        if extra.ending == nil, extra.joined == nil { extra.sent = nil }
        extra.times.finished = Date()
        laid.extra = extra
        laid.digest = ZoneStore.Laid.owed
        try store.noteLaid([laid], in: session)
        guard road?.zone == zone else { return }
        changed(session: session)
    }
}
