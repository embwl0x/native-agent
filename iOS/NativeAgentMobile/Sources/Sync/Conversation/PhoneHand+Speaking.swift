import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `PhoneHand+Speaking.swift` | What this phone writes, and what became of it: a message said, changed or taken back through the one pen, laid in the store only where nothing newer was read; letters; and this phone's own record: whether someone is looking and at which conversation, which a message carries with it, the conversation they are speaking in, how long their last talks took and the newest reading of each sense, one save after another, ringing only when someone starts to look or asks for the pages |

extension PhoneHand {
    func say(_ message: BridgeMessage, during: ZoneMessage.During, pressed: Date,
             progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let (held, transport) = try road()
        guard standing != .missing else { throw ZoneFailure.missing }
        let start = try held.store.place
        try await writing(held) {
            try await BackgroundTime.hold("NativeAgent message") {
                let said = try await UserPen(secret: held.secret, through: transport)
                    .say(message, during: during, pressed: pressed, from: try? await device(held, isLooking: Self.isInFront), progress: progress)
                try await keep(ZoneRead(changed: [said]), held, from: start)
            }
        }
    }

    func change(_ id: UUID, in session: String, to during: ZoneMessage.During) async throws {
        let (held, transport) = try road()
        let name = ZoneName.message(id.uuidString, in: session), start = try held.store.place
        try await writing(held) {
            let there = try await UserPen(secret: held.secret, through: transport).change(name, to: .during(during), known: held.store.thing(name))
            try await keep(there.map { ZoneRead(changed: [$0]) }, held, from: start)
        }
    }

    func takeBack(_ id: UUID, sent: BridgeMessage?, in session: String) async throws -> Bool {
        let (held, transport) = try road()
        let name = ZoneName.message(id.uuidString, in: session), start = try held.store.place
        return try await writing(held) {
            let there = try await UserPen(secret: held.secret, through: transport).takeBack(name, sent: sent, known: held.store.thing(name))
            try await keep(there.map { ZoneRead(changed: [$0]) }, held, from: start)
            return there?.pen != .agent
        }
    }

    private func keep(_ said: ZoneRead?, _ held: Hold, from start: Data?) async throws {
        guard isCurrent(held) else { throw CancellationError() }
        guard let said, try held.store.keep(said.light, from: start) else {
            try await read()
            return
        }
        for session in Set(said.changed.compactMap(\.session)) { ConversationShelf.shared.changed(in: session) }
    }

    func became(_ id: UUID, in session: String) throws -> ConversationPiece? {
        guard let hold else { throw BridgeError.containerUnavailable }
        let name = ZoneName.message(id.uuidString, in: session)
        return try hold.store.thing(name).flatMap { try ConversationPiece(reading: $0, secret: hold.secret) }
    }

    func answer(to run: String, in session: String) throws -> ChatMessage? {
        guard let hold else { throw BridgeError.containerUnavailable }
        func reply(_ thing: ZoneThing) -> ChatMessage? {
            guard let piece = ConversationPiece(thing, secret: hold.secret), piece.record != nil else { return nil }
            return piece.messages.last { $0.isTerminalReply && $0.runId == run }
        }
        if let named = try hold.store.thing(ZoneName.message(ZoneName.answer(to: run).uuidString, in: session)), let answer = reply(named) {
            return answer
        }
        guard let asked = try hold.store.thing(ZoneName.message(run, in: session)) else { return nil }
        return try hold.store.messages(in: session, from: asked.read(ZoneMessage.self).ordinal).reversed().lazy.compactMap(reply).first
    }

    func carry(_ message: BridgeMessage) async throws {
        let (held, transport) = try road()
        let folder = FileManager.default.temporaryDirectory.appending(path: "letter-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let letter = try ZoneLetter.things(for: message, pen: .user, secret: held.secret, in: folder)
        do {
            try await writing(held) { _ = try await transport.saveZone(letter, in: held.zone, unlessChanged: true, rings: true) }
        } catch ZoneFailure.changed {
        } catch let error as DeviceSyncError {
            guard case .transient = error else { throw error }
            throw DeviceSyncSendOutcomeUnknown(message: "iCloud did not say whether it kept this.", cause: error)
        }
    }

    static var isInFront: Bool { UIApplication.shared.applicationState == .active || VoiceLine.shared.phase != .closed }

    private func device(_ held: Hold, isLooking: Bool) async throws -> ZoneDevice {
        let key = try await PhoneSigningIdentity.shared.key()
        var facts = PhoneSenses.shared.setupCheck?.metadata ?? [:]
        if isLooking {
            facts[KnownWord.conversationKey] = ChatStore.inFront
            facts[NAPhoneForegroundPresence.sessionKey] = PhoneRequests.shared.openSession
        }
        return ZoneDevice(id: DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation), name: UIDevice.current.name,
                          looking: isLooking,
                          presence: try NAPhoneForegroundPresence.signedValue(secret: held.secret, facts: facts),
                          drawn: try held.store.drawn())
    }

    private static var speakingIn: String? {
        guard let conversation = VoiceLine.shared.conversation, conversation != ChatStore.nilQueueSessionKey else { return nil }
        return conversation
    }

    func show(isLooking: Bool, rings: Bool = false) async throws {
        let earlier = showing
        let mine = Task {
            _ = await earlier?.result
            try await lay(isLooking: isLooking, rings: rings)
        }
        showing = mine
        try await mine.value
    }

    private func lay(isLooking: Bool, rings: Bool) async throws {
        let (held, transport) = try road()
        if !isLooking { hasShownLooking = false }
        await PhoneSenses.shared.restorationTask?.value
        var looking = try await device(held, isLooking: isLooking)
        let senses = PhoneSenses.shared.standing
        (looking.speakingIn, looking.talks, looking.senses) = (Self.speakingIn, TalkTimings.shared.settled, senses)
        looking.pagesAsked = pagesAsked?.at
        if pagesAsked?.providers == true { looking.openingProviders = true }
        let taken = try held.store.takenRequests()
        if !taken.isEmpty { looking.takenRequests = taken }
        let thing = try ZoneThing(name: ZoneName.device(looking.id), kind: .device, pen: .user, looking).sealed(with: held.secret)
        try await writing(held) {
            _ = try await transport.saveZone([thing], in: held.zone, rings: rings || isLooking && !hasShownLooking)
        }
        guard isCurrent(held) else { return }
        hasShownLooking = isLooking
        PhoneSenses.shared.told = senses
    }

    func askForPages(openingProviders: Bool = false) async throws {
        let (held, _) = try road()
        let me = DeviceApprovalSignature.deviceID(publicKey: try await PhoneSigningIdentity.shared.key().publicKey.rawRepresentation)
        guard isCurrent(held) else { throw CancellationError() }
        let asked = Date()
        if !openingProviders || pagesAsked?.providers != true {
            pagesAsked = (asked, me, openingProviders || pagesAsked?.providers == true)
        }
        try await show(isLooking: Self.isInFront, rings: true)
        guard !openingProviders else { return }
        var shown = asked
        while isCurrent(held) {
            try await read()
            if let answered = now?.answered[me], answered >= asked { return }
            if Date().timeIntervalSince(shown) > NAPhoneForegroundPresence.window / 2 {
                shown = Date()
                try await show(isLooking: Self.isInFront, rings: true)
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw CancellationError()
    }
}
