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

    func takeWhatWaits(_ road: Road) async throws {
        for thing in try road.store.things(.message, pen: .user) where !taking.contains(thing.name) {
            guard let message = try? thing.read(ZoneMessage.self), let sent = message.sent, let session = thing.session,
                  sent.sessionID == session, ZoneName.message(sent.id, in: session) == thing.name else { continue }
            if message.withdrawn == true {
                try await retire(thing, message, sent, road)
                continue
            }
            if message.during == .waits, !UserMessageIntentSignals.isControlHandoff(sent.text) {
                let line = thing.name.dropLast(sent.id.count)
                guard !taking.contains(where: { $0.hasPrefix(line) }), await !isAnswering(session) else { continue }
            }
            taking.insert(thing.name)
            if !UserMessageIntentSignals.isControlHandoff(sent.text) {
                await sync.bridge.phoneArrivals.join(sent.id, in: session)
            }
            Task { await take(thing, message, sent, session, road) }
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
        if let now, now.pen == .user, now.isSealed(with: road.secret) { try road.store.put([now]) }
        else { try road.store.remove([name]) }
        return now
    }

    private func isAnswering(_ session: String) async -> Bool {
        if ChatCancelFlag.inFlightTurns(dataRoot: sync.dataRoot).contains(where: { $0.sessionId == session }) { return true }
        return await sync.bridge.isAnswering(session)
    }

    private func take(_ thing: ZoneThing, _ message: ZoneMessage, _ given: BridgeMessage, _ session: String, _ road: Road) async {
        defer { taking.remove(thing.name) }
        do {
            let sent = try await withFiles(given, message, thing.name, road)
            guard sent.sender == "ios", sent.verifySignature(secret: road.secret) else { throw Refusal.unverified }
            var held = TakenPhoneMessage(message: sent, name: thing.name, isOurs: false)
            let root = sync.dataRoot, secret = road.secret
            try await sync.storage.perform { [held] in try iCloudBridge.keepTaken(held, under: secret, dataRoot: root) }
            guard try await takePen(thing, message, session, ending: nil, road) else {
                try await sync.storage.perform { try iCloudBridge.dropTaken(sent.id, under: secret, dataRoot: root) }
                await sync.bridge.phoneArrivals.leave(sent.id, in: session)
                return
            }
            held.isOurs = true
            try await sync.storage.perform { [held] in try iCloudBridge.keepTaken(held, under: secret, dataRoot: root) }
            try road.store.remove([thing.name])
            if self.road?.zone == road.zone, await !isAnswering(session) { beginAnswer(to: sent, in: session) }
            await sync.bridge.answer(held, under: secret)
        } catch let refusal as Refusal {
            if (try? await takePen(thing, message, session, ending: .init(state: "error", words: refusal.words), road)) == true {
                try? road.store.remove([thing.name])
            }
            await sync.bridge.phoneArrivals.leave(given.id, in: session)
        } catch {
            await sync.bridge.phoneArrivals.leave(given.id, in: session)
            await sync.bridge.recordSendResult(operation: "conversation take", error: error)
            nativeLog("[iCloudBridge] a phone message is not taken yet: %@", error.localizedDescription)
        }
    }

    private func takePen(_ thing: ZoneThing, _ message: ZoneMessage, _ session: String, ending: ZoneMessage.Ending?,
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
            guard try await readAgain(thing.name, road)?.pen == .agent else {
                try road.store.noteLaid([], removed: [thing.name] + files.map(\.name), in: session)
                wake("read")
                return false
            }
        }
        return true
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
        var filled = attachments
        for (index, file) in files.enumerated() {
            guard let slot = filled.firstIndex(where: { $0.id == file.attachment }), filled[slot].base64.isEmpty else { continue }
            let url = folder.appendingPathComponent(String(index))
            do { try await road.transport.fetchZoneFile(ZoneName.file(index, of: name), in: road.zone, to: url) }
            catch ZoneFailure.gone { throw Refusal.fileGone }
            let data = try Data(contentsOf: url)
            guard SHA256Hex.of(data) == file.sha256 else { throw Refusal.unverified }
            filled[slot].base64 = data.base64EncodedString()
        }
        return given.carrying(filled)
    }
}
