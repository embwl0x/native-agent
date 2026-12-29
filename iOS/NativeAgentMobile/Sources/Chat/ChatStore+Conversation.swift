import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Conversation.swift` | What the open conversation shows: its records, the user's words the Mac has not taken yet, and what is being answered |

enum OwnMessageState: Equatable, Sendable {
    case carrying(Int), notSent, unconfirmed, cloudStorage
    case waiting(MacWait, saved: Bool)

    private static let kept = "I’ve kept this on your \(PhoneDevice.name). "

    var line: String {
        switch self {
        case .carrying(let percent): "\(percent)%"
        case .notSent: "Not sent"
        case .unconfirmed: "Delivery unconfirmed"
        case .cloudStorage: OutgoingStop(cause: .cloudStorage).line
        case .waiting(let wait, let saved): (saved ? Self.kept : "") + wait.line
        }
    }

    var isTrouble: Bool { self == .notSent || self == .unconfirmed || self == .cloudStorage }
}

extension ChatStore {
    var transcriptSessionKey: String { queueSessionKey(selectedSessionID) }

    var room: ConversationRoom { ConversationShelf.shared.room(transcriptSessionKey) }

    var messages: [ChatMessage] { projectedMessages(in: room) }

    var transcriptPage: ConversationRoom { ConversationShelf.shared.page(in: shownConversation ?? transcriptSessionKey) }

    func projectedMessages(in room: ConversationRoom) -> [ChatMessage] {
        if room.hasNewer { return room.messages }
        let mine = outgoing.filter { isInSelectedConversation($0) && !belongsElsewhere($0) }
        guard !mine.isEmpty || !room.untaken.isEmpty else { return room.messages }
        let sends = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = room.messages.map { Self.dressed($0, sends[$0.id]) }
        var waiting = room.untaken.compactMap { message in
            guard let send = sends[message.id] else { return message }
            return send.isHeldBack || send.waitsItsTurn ? nil : Self.dressed(message, send)
        }
        waiting += mine.compactMap { send in
            guard !send.isHeldBack, !send.isSetDown, !send.suppressRemoteUserAppend, !send.waitsItsTurn,
                  !room.holds(send.id.uuidString) else { return nil }
            return ChatMessage.pending(id: send.id, run: send.id.uuidString, text: send.text, handed: send.handed, held: send.inHand,
                                       attachments: Self.summaries(send.attachments), at: send.createdAt)
        }
        return saved + waiting.sorted { ($0.at ?? .distantPast, $0.id.uuidString) < ($1.at ?? .distantPast, $1.id.uuidString) }
    }

    var mainConversation: String? { iCloudSyncEngine.shared.chatAnchor?.cleanSessionId }

    var shownConversation: String? { selectedSessionID ?? mainConversation ?? PhoneRoom.mainConversation }

    var shownMessages: [ChatMessage] {
        let messages = self.messages
        return messages.isEmpty ? shownConversation.map { ConversationShelf.shared.window($0) } ?? [] : messages
    }

    var shownReadError: String? { transcriptPage.readError ?? room.readError }

    var isStillComing: Bool {
        let isRead = PhoneHand.shared.standing == .here
        guard let shown = shownConversation else { return !isRead || !ConversationShelf.shared.isBeforeFirstWords }
        guard !begunHere.contains(shown), ConversationShelf.shared.room(shown).messages.isEmpty else { return false }
        return !isRead || (iCloudSyncEngine.shared.sessions.first { $0.id == shown }?.messageCount ?? 0) > 0
    }

    private static func dressed(_ message: ChatMessage, _ send: OutgoingSend?) -> ChatMessage {
        guard let send, !send.attachments.isEmpty, message.attachments.allSatisfy({ $0.base64 == nil }) else { return message }
        var dressed = message
        dressed.attachments = summaries(send.attachments)
        return dressed
    }

    static func summaries(_ attachments: [MultimodalAttachment]) -> [ChatAttachmentSummary] {
        attachments.map { ChatAttachmentSummary($0, fallbackName: $0.type == "image" ? "Photo" : "Attachment") }
    }

    var shownSessionID: String? { isSwitchingSession ? nil : selectedSessionID }

    var openRuns: Set<String> { ConversationShelf.shared.openRuns(transcriptSessionKey) }

    var isLoading: Bool { !openRuns.isEmpty }

    var isAwaitingMac: Bool {
        isLoading || !room.untaken.isEmpty || outgoing.contains { $0.reached == .leaving || $0.reached == .accepted }
    }

    func ownMessageStates(_ messages: [ChatMessage], wait: MacWait?) -> [UUID: OwnMessageState] {
        var states: [UUID: OwnMessageState] = [:]
        for send in outgoing where isInSelectedConversation(send) && !send.isHeldBack && canDeliverQueuedSend(send) {
            if send.stopped?.cause == .cloudStorage {
                states[send.id] = wait == .storage ? .waiting(.storage, saved: send.isKept) : .cloudStorage
            } else if let stopped = send.stopped, needsUser(stopped), !send.isSetDown {
                states[send.id] = send.deliveryUnconfirmed ? .unconfirmed : .notSent
            } else if let percent = sendProgress[send.id] { states[send.id] = .carrying(percent) }
        }
        guard let wait, !transcriptPage.hasNewer else { return states }
        let visible = Set(messages.lazy.filter { $0.role == .user }.map(\.id))
        let asked = transcriptPage.asked
        if let send = queuedSends.first(where: { send in
            guard visible.contains(send.id), isInSelectedConversation(send), canDeliverQueuedSend(send),
                  asked[send.id.uuidString]?.isOpen != false else { return false }
            return send.stopped.map { $0.holdsThoseBehind } ?? true
        }) {
            if states[send.id] == nil || send.stopped?.cause == .account {
                states[send.id] = .waiting(wait, saved: send.isKept)
            }
        } else if let message = messages.last(where: { $0.role == .user && asked[$0.id.uuidString]?.isOpen == true }) {
            let send = outgoingSend(message.id)
            if states[message.id] == nil, send?.pull == nil, send?.isSetDown != true, send.map(canDeliverQueuedSend) ?? true {
                states[message.id] = .waiting(wait, saved: send?.isKept == true)
            }
        }
        return states
    }

    func extendHistory(in session: String, earlier: Bool) async {
        guard selectedSessionID == session, !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        await ConversationShelf.shared.extend(in: session, earlier: earlier)
    }

    func loadHistory(backTo message: UUID, in session: String) async -> Bool? {
        guard selectedSessionID == session, room.readError == nil else { return nil }
        if projectedMessages(in: transcriptPage).contains(where: { $0.id == message }) { return true }
        guard let located = try? await ConversationShelf.shared.show(backTo: message.uuidString, in: session) else { return nil }
        guard located else {
            return selectedSessionID == session && room.readError == nil && PhoneHand.shared.standing == .here && PhoneHand.shared.isWhole ? false : nil
        }
        return selectedSessionID == session ? true : nil
    }

    func isExpiredRequest(_ message: ChatMessage) -> Bool { refused(message) != nil }

    private func refused(_ message: ChatMessage) -> ChatMessage? {
        guard message.role == .assistant, let run = message.runId else { return nil }
        let room = transcriptPage
        guard !room.publishedIDs.contains(message.id), let asked = room.asked[run], !asked.isSaved, asked.ending != nil else { return nil }
        return room.messages.first { $0.role == .user && $0.id.uuidString == run && $0.attachments.isEmpty }
    }

    func sendNow(messageId: UUID, client: PairedMacClient) -> Bool {
        guard let note = transcriptPage.messages.first(where: { $0.id == messageId }), let words = refused(note),
              case .accepted = send(text: words.text, handed: words.handed, inHand: words.inHand, client: client, controls: .phone) else { return false }
        return true
    }

    var regenerationTarget: (id: UUID, sessionID: String, question: UUID)? {
        let room = self.room
        guard room.openRuns.isEmpty, room.untaken.isEmpty, !isSwitchingSession, !transcriptPage.hasNewer,
              let sessionID = selectedSessionID, let answer = room.consecutiveMessages.last, answer.role == .assistant,
              let question = answer.retryQuestion, room.publishedIDs.contains(answer.id), room.readError == nil,
              !outgoing.contains(where: { $0.replacementAssistantMessageID == answer.id && canDeliverQueuedSend($0) }) else { return nil }
        return (answer.id, sessionID, question)
    }
}
