import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `PhoneHand+Speaking.swift` | What this phone writes, and what became of it: a message said, changed or taken back through the one pen, laid in the store only where nothing newer was read; letters; and this phone's own record: whether someone is looking and at which conversation, which a message carries with it, the conversation they are speaking in, how long their last talks took and the newest reading of each sense, one save after another, ringing when someone starts to look, the visible conversation changes or someone asks for pages |

extension PhoneHand {
    func say(_ message: BridgeMessage, during: ZoneMessage.During, pressed: Date,
             progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let (held, transport) = try await road()
        guard standing != .missing else { throw ZoneFailure.missing }
        let start = try held.store.place
        try await writing(held) {
            try await BackgroundTime.hold("NativeAgent message") {
                let said = try await UserPen(secret: held.secret, through: transport)
                    .say(message, during: during, pressed: pressed, from: try? await device(held, isLooking: Self.isInFront).record, progress: progress)
                iCloudBridge.shared.sendAccepted()
                try await keep(ZoneRead(changed: [said]), held, from: start)
            }
        }
    }

    func change(_ id: UUID, in session: String, to wish: UserPen.Wish) async throws -> UserPen.Outcome {
        let (held, transport) = try await road()
        let name = ZoneName.message(id.uuidString, in: session), start = try held.store.place
        return try await writing(held) {
            let result = try await UserPen(secret: held.secret, through: transport).change(name, to: wish, known: held.store.thing(name))
            try await keep(result.thing.map { ZoneRead(changed: [$0]) }, held, from: start)
            guard isCurrent(held) else { throw CancellationError() }
            return result.outcome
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

    enum MessageState { case absent, marked, present(ConversationPiece) }

    func messageState(_ id: UUID, in session: String) throws -> MessageState {
        guard let hold else { throw BridgeError.containerUnavailable }
        let name = ZoneName.message(id.uuidString, in: session)
        guard let thing = try hold.store.thing(name) else { return .absent }
        guard let piece = try ConversationPiece(reading: thing, secret: hold.secret) else { return .marked }
        return .present(piece)
    }

    func carry(_ message: BridgeMessage) async throws {
        let (held, transport) = try await road()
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

    private func device(_ held: Hold, isLooking: Bool) async throws -> (record: ZoneDevice, chat: String?) {
        let key = try await PhoneSigningIdentity.shared.key()
        let isLooking = isLooking && Self.isInFront
        var facts = PhoneSenses.shared.setupCheck?.metadata ?? [:]
        let chat = isLooking ? ChatStore.inFront : nil
        if isLooking {
            facts[KnownWord.conversationKey] = chat
            facts[NAPhoneForegroundPresence.sessionKey] = PhoneRequests.shared.openSession
        }
        return (ZoneDevice(id: DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation), name: UIDevice.current.name,
                          looking: isLooking,
                          presence: try NAPhoneForegroundPresence.signedValue(secret: held.secret, facts: facts),
                          drawn: try held.store.drawn()), chat)
    }

    private static var speakingIn: String? {
        guard let conversation = VoiceLine.shared.conversation, conversation != ChatStore.nilQueueSessionKey else { return nil }
        return conversation
    }

    func visibilityChanged() {
        guard !tellingVisibility, Self.isInFront, iCloudBridge.shared.usesCloudKitDeviceTransport else { return }
        tellingVisibility = true
        Task {
            defer { tellingVisibility = false }
            while Self.isInFront, shownChat != ChatStore.inFront {
                do { try await show(isLooking: true, onlyVisibility: true) }
                catch { return }
            }
        }
    }

    func show(isLooking: Bool, rings: Bool = false, onlyVisibility: Bool = false) async throws {
        let earlier = showing
        let mine = Task {
            _ = await earlier?.result
            if onlyVisibility, !Self.isInFront || shownChat == ChatStore.inFront { return }
            try await lay(isLooking: isLooking, rings: rings)
        }
        showing = mine
        try await mine.value
    }

    private func lay(isLooking: Bool, rings: Bool) async throws {
        let (held, transport) = try await road()
        await PhoneSenses.shared.restorationTask?.value
        let signed = try await device(held, isLooking: isLooking)
        var looking = signed.record
        let senses = PhoneSenses.shared.standing
        (looking.speakingIn, looking.talks, looking.senses) = (Self.speakingIn, TalkTimings.shared.settled, senses)
        looking.pagesAsked = pagesAsked?.at
        if pagesAsked?.providers == true { looking.openingProviders = true }
        let taken = try held.store.takenRequests()
        if !taken.isEmpty { looking.takenRequests = taken }
        let thing = try ZoneThing(name: ZoneName.device(looking.id), kind: .device, pen: .user, looking).sealed(with: held.secret)
        try await writing(held) {
            _ = try await transport.saveZone([thing], in: held.zone, rings: rings || signed.chat != shownChat || looking.looking && !hasShownLooking)
        }
        guard isCurrent(held) else { return }
        shownChat = signed.chat
        hasShownLooking = looking.looking
        if looking.looking, signed.chat != ChatStore.inFront { visibilityChanged() }
        PhoneSenses.shared.told = senses
    }

    func askForPages(openingProviders: Bool = false) async throws {
        let (held, _) = try await road()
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
