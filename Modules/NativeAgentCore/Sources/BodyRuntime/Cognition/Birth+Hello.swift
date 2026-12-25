import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Birth+Hello.swift` | The hello said at birth, once: the ruled opening words, written by the agent itself with no model call, then the one card for every macOS grant still off, or the look at the day when none is; the opening is written down once with its conversation and who spoke first, and every step is named by the birth, so a rerun does only what is missing |

extension Birth {
    private static let hello = """
        Hi, I'm here on your Mac.

        What do you want me to be for you? Don't be shy \u{2014} that's what this app is built around. A partner, a friend, a coworker, \
        an assistant \u{2014} or something in your own words. Whatever fits, I can still help with everyday things. We can figure it out \
        as we go, too.
        """

    @MainActor @discardableResult
    public static func greet(in session: String, engine: NativeAgentEngine) async throws -> Bool {
        let root = engine.dataRoot, store = ExperienceStore.at(root)
        guard let born = try await latest(dataRoot: root), let once = helloOnce(of: born),
              try await store.experience(Happening.id(once: once)) == nil else { return false }
        let opening = once + ":opening"
        if try await store.experience(Happening.id(once: opening)) == nil {
            let met = try await userSpoke(since: DeskClock.parseISO(born.at) ?? .distantPast, dataRoot: root)
            try await Attention.postMoment(Happening(.moment, subject: helloSubject, door: subject, who: "self",
                words: met ? "The user spoke first." : "The first word is mine.", once: opening, route: session,
                shows: met ? userFirst : nil, settled: true), dataRoot: root)
        }
        guard let opened = try await store.experience(Happening.id(once: opening))?.happening, let home = opened.route else {
            throw Attention.RecordError.missingHappening(Happening.id(once: opening))
        }
        let met = opened.shows == userFirst
        let turn = ownTurn(in: home, dataRoot: root, run: helloRun(once))
        if !met {
            try await engine.chatClient(profile: .bridge).appendAnswerForAskingChat(sessionID: home, text: hello, attachments: [],
                surface: "chat", deliveryID: once, turn: turn)
        }
        let cardID = TranscriptMessageID.derived(once).uuidString.lowercased()
        if let raised = try await engine.interactions.interaction(id: cardID, sessionID: home) {
            if raised.state.isOpen {
                _ = try await engine.interactions.filePermissionRequest(raised, sessionID: home, origin: ownEnvelope, turn: turn)
            }
        } else if var card = InlineInteractionRegistry.permission(await SystemPermissionSense.off().map(\.id),
            why: "Choose one by one or skip. I’ll check your day with what’s on. Change access in Trust.", declineConsequence: "") {
            card.id = cardID
            card.title = "My senses on this Mac"
            card.persistenceNote = nil
            _ = try await engine.interactions.filePermissionRequest(card, sessionID: home, origin: ownEnvelope, turn: turn)
        } else {
            try await takeLook(once, in: home, dataRoot: root)
        }
        try await Attention.postChecked(Happening(.moment, subject: helloSubject, door: subject, who: "self",
            words: met ? "The user spoke first, so the hello was theirs." : "I said hello.", once: once, settled: true), dataRoot: root)
        return true
    }

    private static let userFirst = "user"

    @concurrent private static func userSpoke(since: Date, dataRoot: URL) async throws -> Bool {
        await ChatHistoryIndex.joinPendingAbsorptions()
        return try !ChatHistoryIndex.shared(dataRoot: dataRoot).ownerActivity(since: since, until: Date(),
            telegramOwnerUserId: TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false)?.ownerUserId).isEmpty
    }
}
