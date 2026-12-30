import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Taking.swift` | A phone's message becomes the Mac's: its files and the words too long for its record fetched, itself held here, then the pen taken only if nobody changed it first, and only then answered; one that cannot be started ends in words and the line moves on |

extension ZoneHand {
    private enum Refusal: Error {
        case unverified, fileGone

        var words: String {
            switch self {
            case .unverified: "This Mac could not verify that message, so it wasn't started. Pair this device again, then send it again."
            case .fileGone: "A file sent with that message is no longer in iCloud, so it wasn't started. Attach the file and send it again."
            }
        }
    }

    func names(of name: String, _ message: ZoneMessage?) -> [String] {
        [name] + (message?.files ?? []).indices.map { ZoneName.file($0, of: name) }
    }

    private func retire(_ thing: ZoneThing, _ message: ZoneMessage, _ sent: BridgeMessage, _ road: Road) async throws {
        do { try await road.transport.saveZone([thing], in: road.zone, unlessChanged: true) }
        catch let failure as ZoneFailure where failure == .changed || failure == .gone {
            _ = try await readAgain(thing.name, road)
            return
        }
        try await road.transport.saveZone([], removing: names(of: thing.name, message), in: road.zone)
        let root = sync.dataRoot, secret = road.secret
        try await sync.storage.perform { try iCloudBridge.dropTaken(sent.id, under: secret, dataRoot: root) }
        try road.store.noteLaid([], removed: names(of: thing.name, message), in: thing.session)
        try road.store.remove([thing.name])
    }

    private func readAgain(_ name: String, _ road: Road) async throws -> ZoneThing? {
        let now = try await road.transport.zoneThing(name, in: road.zone)
        if let now, !now.isSealed(with: road.secret) { throw DeviceSyncError.unauthorized }
        if let now, now.pen == .user { try road.store.put([now]) }
        else { try road.store.remove([name]) }
        return now
    }

    private func isAnswering(_ session: String) async -> Bool {
        if ChatCancelFlag.inFlightTurns(dataRoot: sync.dataRoot).contains(where: { $0.sessionId == session }) { return true }
        return await sync.bridge.isAnswering(session)
    }

    func take(_ arrival: Arrival, held: TakenPhoneMessage?, _ road: Road) async {
        let session = arrival.session, id = arrival.id, name = ZoneName.message(id, in: session)
        let root = sync.dataRoot, secret = road.secret
        defer {
            woken.remove(arrival.key)
            arrivals.removeAll { $0.key == arrival.key }
            admissionChanged()
        }
        var held = held
        while self.road === road {
            do {
                if var taken = held {
                    if !isFirst(arrival), !arrivals.contains(where: { $0.key == arrival.key && $0.registered }) {
                        await rest(arrival.key)
                        continue
                    }
                    if !taken.isOurs {
                        let now = try await readAgain(name, road)
                        guard let body = try await openPickup(now, for: taken, road) else {
                            try road.store.noteLaid([], removed: names(of: name, road.store.laid(name)?.laid.extra), in: session)
                            try await sync.storage.perform { try iCloudBridge.dropTaken(id, under: secret, dataRoot: root) }
                            held = nil
                            continue
                        }
                        if try road.store.laid(name) == nil {
                            try road.store.noteLaid([.init(name: name, digest: digest(of: body), ordinal: body.place, extra: body)], in: session)
                        }
                        taken.isOurs = true
                        try await sync.storage.perform { [taken] in try iCloudBridge.keepTaken(taken, under: secret, dataRoot: root) }
                        held = taken
                    }
                    if try road.store.thing(name) != nil { try road.store.remove([name]) }
                    guard self.road === road else { return }
                    if let i = arrivals.firstIndex(where: { $0.key == arrival.key }) { arrivals[i].device = taken.device }
                    if await sync.bridge.answer(taken, under: secret) { return }
                    guard self.road === road else { return }
                    await rest(arrival.key, for: NAMacPresence.receiveInterval)
                    continue
                }
                guard let thing = try road.store.thing(name) else { return }
                let message = try thing.read(ZoneMessage.self)
                guard thing.pen == .user, let given = message.sent, given.id == id, given.sessionID == session else { return }
                if message.withdrawn == true {
                    try await retire(thing, message, given, road)
                    continue
                }
                sorts(arrival, waits: message.during == .waits)
                let prepared: Result<BridgeMessage, Refusal>
                do {
                    let sent = try await withFiles(given, message, name, road)
                    guard sent.sender == "ios", sent.verifySignature(secret: secret) else { throw Refusal.unverified }
                    prepared = .success(sent)
                } catch let refusal as Refusal { prepared = .failure(refusal) }
                while self.road === road, try road.store.thing(name) == thing {
                    if isFirst(arrival) {
                        if arrival.control || message.during != .waits { break }
                        if await !isAnswering(session) { break }
                    } else if message.during != .waits, await isAnswering(session), passes(arrival) { break }
                    guard self.road === road else { return }
                    await rest(arrival.key)
                }
                guard self.road === road, try road.store.thing(name) == thing else { continue }
                switch prepared {
                case .failure(let refusal):
                    if try await takePen(thing, message, session, ending: .init(state: "error", words: refusal.words), road) {
                        try road.store.remove([name])
                        return
                    }
                case .success(let sent):
                    var taken = TakenPhoneMessage(message: sent, name: name, isOurs: false, pickup: try pickup(message), device: message.device?.id)
                    try await sync.storage.perform { [taken] in try iCloudBridge.keepTaken(taken, under: secret, dataRoot: root) }
                    held = taken
                    guard self.road === road else { return }
                    guard try await takePen(thing, message, session, held: taken, ending: nil, road) else {
                        try await sync.storage.perform { try iCloudBridge.dropTaken(id, under: secret, dataRoot: root) }
                        held = nil
                        continue
                    }
                    taken.isOurs = true
                    try await sync.storage.perform { [taken] in try iCloudBridge.keepTaken(taken, under: secret, dataRoot: root) }
                    held = taken
                    if await !isAnswering(session), self.road === road { beginAnswer(to: taken.message, in: session) }
                }
            } catch {
                await note("conversation take", error)
                guard self.road === road else { return }
                await rest(arrival.key, for: NAMacPresence.receiveInterval, after: error)
            }
        }
    }

    private func takePen(_ thing: ZoneThing, _ message: ZoneMessage, _ session: String, held: TakenPhoneMessage? = nil, ending: ZoneMessage.Ending?,
                         _ road: Road) async throws -> Bool {
        var body = message
        body.during = nil
        body.device = nil
        body.ending = ending
        body.times.saved = thing.saved?.at
        body.times.taken = Date()
        body.times.finished = ending == nil ? nil : Date()
        let place = try road.store.lastPlace(in: session) + 1
        body.place = place
        let taken = try ZoneThing(name: thing.name, kind: .message, pen: .agent, session: session, body, at: thing.at,
                                  saved: thing.saved).sealed(with: road.secret)
        let files = (body.files ?? []).enumerated().map { index, file in
            ZoneStore.Laid(name: ZoneName.file(index, of: thing.name), digest: file.sha256)
        }
        try road.store.noteLaid([ZoneStore.Laid(name: thing.name, digest: digest(of: body), ordinal: place, extra: body)] + files, in: session)
        do { try await road.transport.saveZone([taken], in: road.zone, unlessChanged: true) }
        catch let failure as ZoneFailure where failure == .changed || failure == .gone {
            let now = try await readAgain(thing.name, road)
            guard let held, try await openPickup(now, for: held, road) != nil else {
                try road.store.noteLaid([], removed: [thing.name] + files.map(\.name), in: session)
                wake("read")
                return false
            }
        }
        return true
    }

    private func pickup(_ body: ZoneMessage) throws -> String {
        SHA256Hex.of(utf8: try ZoneThing.text(ZoneMessage(sent: body.sent, files: body.files)))
    }

    func openPickup(_ now: ZoneThing?, for held: TakenPhoneMessage, _ road: Road) async throws -> ZoneMessage? {
        guard let now, now.kind == .message, now.pen == .agent, now.name == held.name,
              let session = held.message.sessionID, now.session == session, now.name == ZoneName.message(held.message.id, in: session),
              now.isSealed(with: road.secret), let body = try? now.read(ZoneMessage.self),
              body.ending == nil, body.withdrawn != true, body.joined == nil, body.times.finished == nil,
              let sent = body.sent, sent.id == held.message.id, sent.sessionID == session else { return nil }
        if let expected = held.pickup { return try pickup(body) == expected ? body : nil }
        if let original = try road.store.laid(now.name)?.laid.extra,
           original.sent != sent || original.files != body.files { return nil }
        do { return try await withFiles(sent, body, now.name, road) == held.message ? body : nil }
        catch is Refusal { return nil }
    }

    private func withFiles(_ given: BridgeMessage, _ message: ZoneMessage, _ name: String, _ road: Road) async throws -> BridgeMessage {
        guard let files = message.files, !files.isEmpty else { return given }
        var given = given
        if let index = files.firstIndex(where: \.isWhole) {
            do {
                guard let whole = try await files[index].message(ZoneName.file(index, of: name), in: road.zone, through: road.transport),
                      whole.id == given.id, whole.sessionID == given.sessionID else { throw Refusal.unverified }
                given = whole
            } catch ZoneFailure.gone { throw Refusal.fileGone }
        }
        guard let attachments = given.attachments else { return given }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("taken-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let filled = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var result = attachments
            for (index, file) in files.enumerated() {
                guard let slot = attachments.firstIndex(where: { $0.id == file.attachment }), attachments[slot].base64.isEmpty else { continue }
                group.addTask {
                    let url = folder.appendingPathComponent(String(index))
                    do { try await road.transport.fetchZoneFile(ZoneName.file(index, of: name), in: road.zone, to: url) }
                    catch ZoneFailure.gone { throw Refusal.fileGone }
                    let data = try Data(contentsOf: url)
                    guard SHA256Hex.of(data) == file.sha256 else { throw Refusal.unverified }
                    return (slot, data.base64EncodedString())
                }
            }
            for try await (slot, value) in group { result[slot].base64 = value }
            return result
        }
        return given.carrying(filled)
    }
}
