import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Reading.swift` | What the phones wrote after this Mac's place: their messages, their letters and their own presence, which a message brings with it, the conversation someone speaks in there opened as a composer opens it (`HeldOpenings`), how long their last talks took, times only, the newest reading of each sense, and the pages it asks for though nobody looks; a page that could not be fetched is asked for again; the zone is read first and made only when it is missing, and each device’s answer stays after handling |

extension ZoneHand {
    func readWhatChanged(_ road: Road) async throws -> Int {
        var isFirst = false, found = 0
        while true {
            let start = try road.store.place
            var page: ZoneRead
            do { page = try await road.transport.readZone(road.zone, after: start) }
            catch ZoneFailure.missing {
                try await layAgain(road)
                return 0
            } catch ZoneFailure.placeExpired {
                guard let start else { throw ZoneFailure.placeExpired }
                try road.store.forgetPlace(start)
                continue
            }
            page.changed.removeAll { ($0.pen != .user && !Self.requestLetter($0)) || !$0.isSealed(with: road.secret) }
            if !isFirst, page.changed.contains(where: { $0.kind == .device }) { isFirst = try await !isAwaited(road) }
            guard try road.store.keep(page, from: start) else { continue }
            if start == nil || !page.deleted.isEmpty || page.changed.contains(where: { $0.kind == .device || $0.kind == .letter }) {
                requestsChanged = true
            }
            if start == nil || page.deleted.contains(where: { $0.hasPrefix("m.") }) || page.changed.contains(where: { $0.kind == .message }) { messagesChanged = true }
            if start == nil || page.changed.contains(where: { $0.kind == .letter && $0.pen == .user }) { lettersChanged = true }
            found += page.changed.count
            for thing in page.changed where thing.pen == .user { await meet(thing, road) }
            if !page.more { break }
        }
        if isFirst { wake() }
        readLetters(road)
        await watch(road)
        return found
    }

    private func watch(_ road: Road) async {
        guard !isWatched, watchTried.map({ $0.duration(to: .now) >= .seconds(NAMacPresence.receiveInterval) }) ?? true else { return }
        watchTried = .now
        let failure = await road.transport.registerPush([.messages], pairing: road.secret)[.messages]?.failure
        guard self.road === road else { return }
        isWatched = failure == nil
        await sync.bridge.noteWatch(failure)
    }

    private func meet(_ thing: ZoneThing, _ road: Road) async {
        let word: ZoneDevice? = switch thing.kind {
        case .device: try? thing.read(ZoneDevice.self)
        case .message: (try? thing.read(ZoneMessage.self))?.device
        default: nil
        }
        if let device = word, thing.kind == .device, !device.id.isEmpty, thing.name == ZoneName.device(device.id) {
            await sync.bridge.takeSenses(device.senses, device: device.id)
        }
        guard let device = word, !device.id.isEmpty, let at = thing.saved?.at,
              await sync.bridge.acceptPhoneForegroundPresence(device.presence, writtenAt: at, originatingPairing: road.secret,
                                                              device: device.id, isLooking: device.looking,
                                                              isPress: thing.kind == .message) else { return }
        await noteDrawn(device, road)
        sync.phonesLooking.tell()
        noteTalks(device, road)
        guard sync.phonesLooking.isLatest(device.id, at: at) else { return }
        let fresh = thing.kind == .device && Date().timeIntervalSince(at) < NAPhoneForegroundPresence.window
        if fresh { answerAsking(device, road: road) }
        await hold(fresh && device.looking ? device.speakingIn : nil, for: device.id)
    }

    private func answerAsking(_ device: ZoneDevice, road: Road) {
        guard let asked = device.pagesAsked, asked > (pagesAsked[device.id] ?? .distantPast) else { return }
        pagesAsked[device.id] = asked
        Task {
            if device.openingProviders == true {
                await ProvidersFacade.readPlans(at: sync.dataRoot)
                if self.road === road { await (try? sync.owner)?.pages.refresh(page: "providers") }
            }
            guard self.road === road else {
                if pagesAsked[device.id] == asked { pagesAsked[device.id] = nil }
                return
            }
            await sync.engine.answer(device.id, asked: asked)
        }
    }

    private func hold(_ session: String?, for device: String) async {
        guard let openings = try? sync.owner.openings else { return }
        if let last = speaking[device], last.session != session {
            speaking[device] = nil
            await openings.end(last.opening, in: last.session)
        }
        guard let session, let opening = await openings.hold("", in: session, surface: "ios") else { return }
        speaking[device] = (session, opening)
    }

    private func noteTalks(_ device: ZoneDevice, _ road: Road) {
        let key = "talked." + device.id
        let last = (try? road.store.note(key)).flatMap { Double($0) } ?? 0
        for talk in device.talks where talk.at.timeIntervalSince1970 > last {
            TurnTraceBus.fire(TurnTraceEvent(turnId: talk.message, ts: talk.at, kind: "phone.talk", surface: "ios",
                payload: .object(["messageId": .string(talk.message), "quiet": .bool(talk.quiet), "ms": .object(talk.ms.mapValues { .double($0) })]),
                turn: nil))
        }
        guard let newest = device.talks.map(\.at.timeIntervalSince1970).max(), newest > last else { return }
        try? road.store.setNote(key, String(newest))
    }

    private func noteDrawn(_ device: ZoneDevice, _ road: Road) async {
        guard !device.drawn.isEmpty else { return }
        let key = "drawn." + device.id
        do {
            let note = try road.store.note(key)
            let previous: Set<String>
            if let note, let through = Double(note) {
                previous = Set(device.drawn.filter { $0.at.timeIntervalSince1970 < through }.map(\.message))
            } else if let note {
                previous = try JSONDecoder().decode(Set<String>.self, from: Data(note.utf8))
            } else { previous = [] }
            var seen = previous.intersection(device.drawn.map(\.receipt))
            for drawn in device.drawn where !seen.contains(drawn.receipt) {
                do {
                    let matched = try await sync.phoneDrew(drawn)
                    if !matched && drawn.ended == true { continue }
                } catch {
                    nativeLog("[known] what the phone showed was not kept: %@", error.localizedDescription)
                    continue
                }
                seen.insert(drawn.receipt)
                TurnTraceBus.fire(TurnTraceEvent(turnId: drawn.message, ts: drawn.at, kind: "phone.drawn", surface: "ios",
                    payload: .object(["messageId": .string(drawn.message), "at": .string(NativeTimestampFormat.fractionalZulu(drawn.at))]),
                    turn: nil))
            }
            if seen != previous || note.flatMap({ Double($0) }) != nil {
                try road.store.setNote(key, String(decoding: try JSONEncoder().encode(seen.sorted()), as: UTF8.self))
            }
        } catch { nativeLog("[known] the phone's reading place could not be kept: %@", error.localizedDescription) }
    }

    private func readLetters(_ road: Road) {
        guard letters == nil, lettersChanged || requestsChanged else { return }
        letters = Task { [weak self] in await self?.handleLetters(road) }
    }

    private func handleLetters(_ road: Road) async {
        defer { letters = nil }
        var tried: Set<String> = []
        guard isRunning, self.road === road else { return }
        let read = lettersChanged
        lettersChanged = false
        while read, isRunning, self.road === road {
            let waiting: [ZoneThing]
            do { waiting = try road.store.letters(pen: .user).filter { !tried.contains($0.name) } }
            catch {
                lettersChanged = true
                await note("phone letters", error)
                break
            }
            guard let letter = waiting.first(where: isControl) ?? waiting.first else { break }
            tried.insert(letter.name)
            var isAnswer = false
            let message: BridgeMessage?
            do { message = try await ZoneLetter.message(in: letter, through: road.transport, zone: road.zone) }
            catch {
                lettersChanged = true
                nativeLog("[iCloudBridge] a long phone letter could not be fetched yet: %@", error.localizedDescription)
                continue
            }
            if message == nil, (try? letter.read(BridgeMessage.self))?.metadata?["kind"] == PhoneRequestResult.messageKind { lettersChanged = true; continue }
            if let message {
                isAnswer = message.metadata?["kind"] == PhoneRequestResult.messageKind
                guard await sync.bridge.receive(message) else { lettersChanged = true; continue }
            }
            do {
                try road.store.handled(letter: letter.name, stays: isAnswer)
                let done = Array(try road.store.handledLetters(pen: .user, stayedSince: Date() - Self.letterLife).prefix(200))
                try await road.transport.saveZone([], removing: done, in: road.zone)
                try road.store.remove(done)
            } catch { lettersChanged = true; nativeLog("[iCloudBridge] a handled phone letter could not be cleared: %@", error.localizedDescription) }
        }
        guard isRunning, self.road === road, requestsChanged else { return }
        requestsChanged = false
        do { try await reconcileRequests(road) }
        catch {
            requestsChanged = true
            nativeLog("[PhoneRequest] request reconciliation: %@", error.localizedDescription)
        }
    }

    private nonisolated func isControl(_ letter: ZoneThing) -> Bool {
        guard let message = try? letter.read(BridgeMessage.self) else { return false }
        return message.metadata?["kind"] == PhoneRequestResult.messageKind
            || message.metadata?["kind"] == "icloud_action" && message.text.contains("\"cancelChat\"")
    }
}
