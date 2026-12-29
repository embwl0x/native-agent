import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+SentMessages.swift` | The one door everything the user sends goes through: where it goes, the conversation it waits for and whether its words may be a command are fixed at the press, with what the user held there, reserved at that press (`HandTake`) and kept by the message from then on, through a refusal, Send again and Edit; one ordered line per place for sends and clears; a reply typed into a notification goes the same way (`answer`), with the notification as what the user held; one sent while no body is there stands as sent and goes from the next window, once: a conversation's under its own id, a contact's only when it had not left this window; a command is refused; a message stands in its place's kept words before the composer lets them go, and keeps its id and place; its own receipt settles it, a page's ask bar, the question it answers and the made piece it asks about hear how the turn that took it ended (`hearEnd`), and one that did not go stays with its reason, Send again, Edit and Remove; all of a place's words and lines move together when it gets its conversation; the screen picture sent in one click, unless the user has left |

@MainActor
extension AppModel {
    static func contactPlace(_ contact: String) -> String { "contact:" + contact }
    static func route(to place: String) -> SentMessage.Route {
        place.hasPrefix(contactPlace("")) ? .contact(String(place.dropFirst(contactPlace("").count))) : .conversation
    }
    static func takesFiles(_ place: String) -> Bool { !place.hasPrefix(contactPlace("")) }

    func readiness(in place: String, to destination: String? = nil) -> ComposerReadiness {
        let draft = composerDraft(for: place)
        let attachments = chatPendingAttachments[place] ?? []
        if capturing(in: place) { return .held(Self.capturingHold) }
        guard draft.hasVisibleText || draft.dictating || !attachments.isEmpty else { return .empty }
        if let issue = draft.issue { return .held(issue) }
        return sendHold(attachments, to: destination ?? place).map(ComposerReadiness.held) ?? .ready
    }

    private static let capturingHold = "Taking a picture of your screen."

    func attachmentHold(_ attachments: [FaceAttachment]) -> String? {
        var first: String?
        for file in attachments where file.isPreparing {
            if chatAttachmentFailures[file.id] != nil { return file.askedBack }
            if first == nil { first = file.name }
        }
        return first.map { "Still preparing " + $0 + "." }
    }

    private func sendHold(_ attachments: [FaceAttachment], to destination: String) -> String? {
        if let hold = attachmentHold(attachments) { return hold }
        if destination.isEmpty { return chatPlaces[""]?.refusal == nil ? "Still opening our conversation." : "No conversation is open to send this to." }
        if capturing(in: destination) { return Self.capturingHold }
        if destination.hasPrefix(Self.contactPlace("bot:")) {
            let thread = face.slot(.contactThread(String(destination.dropFirst(Self.contactPlace("").count))))
            let answering = thread.select("running", as: ContactThreadFace.self) { $0?.flight?.isRunning } == true
            return answering ? (thread.select("label", as: ContactThreadFace.self) { $0?.label } ?? "This helper") + " is still answering." : nil
        }
        return !destination.hasPrefix(Self.contactPlace("")) && savingChatChoice ? "Saving the model you picked." : nil
    }

    func submitComposer(in session: String, owner: UUID, literal: Bool = false, while stillHere: @escaping @MainActor () -> Bool = { true },
                        command: (@MainActor (String) -> Void)? = nil, sent: @escaping @MainActor () -> Void) {
        guard readiness(in: session) == .ready else { return }
        submitComposer(in: session, holding: hands[session].reserve(), viewpoint: sentFrom(session), owner: owner, literal: literal, while: stillHere, command: command, sent: sent)
    }

    private func submitComposer(in session: String, holding held: HandTake?, viewpoint: MessageViewpoint?, owner: UUID, literal: Bool, while stillHere: @escaping @MainActor () -> Bool,
                                command: (@MainActor (String) -> Void)?, sent: @escaping @MainActor () -> Void) {
        let draft = composerDraft(for: session)
        if draft.settleDictation(owner: owner, then: {
            guard stillHere(), self.readiness(in: session) == .ready else { return }
            self.submitComposer(in: session, holding: held, viewpoint: viewpoint, owner: owner, literal: literal, while: stillHere, command: command, sent: sent)
        }) { return }
        switch literal ? .sendAsMessage : ChatSlashCommandRouting.decide(text: draft.text, supportsDispatch: command != nil) {
        case .dispatch(let line): command?(line)
        case .unknownCommand(let name): draft.hold(because: ChatSlashCommandRouting.unknownMessage(command: name))
        case .unsupportedHere(let name): draft.hold(because: ChatSlashCommandRouting.unsupportedMessage(command: name))
        case .sendAsMessage:
            sendComposer(submission(in: session, viewpoint: viewpoint), holding: held)
            sent()
        }
    }

    func hand(in session: String) -> ConversationHand? {
        session.hasPrefix(Self.contactPlace("")) ? nil : hands[session]
    }

    func sendComposer(_ submission: ComposerSubmission, holding held: HandTake?, adding: [FaceAttachment] = [], text: String? = nil, before: String = "",
                      route: SentMessage.Route = .conversation, to destination: String? = nil, askedFrom: String? = nil) {
        let submitted = submission.snapshot
        let place = destination ?? submitted.session
        let draft = composerDraft(for: submitted.session)
        if place == activeChatSessionId { WorkPaneState.shared.endPreviewChoice() }
        let clips: [String: DictatedSpan] = text != nil ? [:] : submission.clips.mapValues { clip in
            var clip = clip
            clip.follow(EditedRange(range: 0..<0, count: before.utf16.count))
            return clip
        }
        let message = SentMessage(text: before + (text ?? submitted.text), attachments: submitted.attachments + adding, clips: clips,
                                  route: route, origin: origin(of: route), askedFrom: askedFrom,
                                  inHand: held?.thing, offer: text == nil && before.isEmpty ? submission.offer : nil,
                                  cardShown: text == nil && route == .conversation ? submission.cardShown : nil,
                                  viewpoint: route == .conversation && place == submitted.session ? submission.viewpoint : nil)
        held?.went()
        if let question = message.inHand?.asked { hands.answered(question) }
        draft.remark = nil
        keep(message, in: place)
        if case .command(.persona, _) = route {
            let sent = deliver(message, in: place)
            let edited = draft.editedAt
            Task { @MainActor in
                if let error = await sent.value {
                    if draft.editedAt == edited { draft.hold(because: error.localizedDescription) }
                } else {
                    clearChatDraftAfterSend(submitted.text, sessionId: submitted.session, editedAt: edited)
                }
            }
            return
        }
        _ = clearFaceAcceptedComposer(.init(submitted))
        for followed in message.followedAt { askBar[followed] = following(message, in: place) }
        deliver(message, in: place)
    }

    func askForVariations(of version: FaceMakeVersion, as id: UUID) async -> FaceActOutcome {
        let text = "Make variations of this version using the original request, pictures and settings."
        let message = SentMessage(id: id.uuidString, text: text, inHand: .made(version), whileSelected: true)
        if let failure = await post(message, in: activeChatSessionId).value { return isSending(message.id) ? Self.stillSending : .interrupted(failure) }
        return .init(words: Self.asked, effects: .known, accepted: true)
    }

    func answer(_ reply: BannerReply) async -> (any Error)? {
        var message = SentMessage(id: reply.id.uuidString, text: reply.text, inHand: reply.alert, bannerID: reply.id)
        if let reason = reply.refused {
            guard whereSent(reply.id.uuidString) == nil else { return nil }
            message.submittedAt = reply.at
            message.standing = .refused("Didn’t go. " + reason)
            chatSent[reply.session, default: []].append(message)
            if chatSpoken[reply.session] == nil { chatSpoken[reply.session] = reply.at }
            return nil
        }
        return await post(message, in: reply.session).value
    }

    func saidStands(_ id: UUID) async throws -> FaceActOutcome {
        if isSending(id.uuidString) { return Self.stillSending }
        guard let asked = chatAsked[id.uuidString] else {
            return .init(failure: WireFailure(code: "message_not_sent", message: "It was not sent.", cause: nil, effects: .none), effects: .none, accepted: true)
        }
        var outcome = FaceActOutcome(effects: .known, accepted: true)
        if !asked.isTaken { outcome = try .reply(await client.act(.readWork(id, saidIn: asked.session))) }
        if outcome.failure == nil { outcome.words = Self.asked }
        outcome.accepted = true
        return outcome
    }

    private static let asked = "Asked in our conversation."
    private static let stillSending = FaceActOutcome(words: "Still sending.", effects: .unknown)

    private func isSending(_ id: String) -> Bool {
        whereSent(id).flatMap { chatSent[$0.place]?[$0.index].standing } == .sending
    }

    private func post(_ message: SentMessage, in place: String) -> Task<(any Error)?, Never> {
        keep(message, in: place)
        return deliver(message, in: place)
    }

    private func keep(_ message: SentMessage, in place: String) {
        chatSent[place, default: []].append(message)
        if message.route == .conversation { chatSpoken[place] = message.submittedAt }
        picture.keepWords(in: place)
    }

    func resumeSent(_ sent: [SentMessage], in place: String) {
        chatSent[place] = sent + (chatSent[place] ?? [])
        if chatSpoken[place] == nil { chatSpoken[place] = sent.last?.submittedAt }
        for message in sent.reversed() where message.standing == .sending {
            for followed in message.followedAt where askBar[followed] == nil { askBar[followed] = following(message, in: place) }
        }
        for message in sent where message.standing == .sending { deliver(message, in: place) }
    }

    func resumeFollowing(_ pages: [String: AskBarSent], in session: String) {
        for (place, sent) in pages where askBar[place] == nil && sent.session == session && sent.accepted && sent.end == nil {
            askBar[place] = sent
            if messageFollowers[sent.message] == nil {
                hearEnd(in: session, message: sent.message, turn: sent.turn)
            }
        }
    }

    private func origin(of route: SentMessage.Route) -> String? {
        if case .contact = route { activeChatSessionId } else { nil }
    }

    func sendCommand(_ route: ChatSlashCommandRoute, argument: String, in session: String) {
        if let usage = Self.slashUsage(route, argument: argument) {
            composerDraft(for: session).hold(because: usage)
            return
        }
        if route == .new {
            composerDraft(for: session).edit("")
            startConversation()
            return
        }
        var submitted = submission(in: session)
        submitted.snapshot.attachments = []
        sendComposer(submitted, holding: nil, text: "/" + route.rawValue + (argument.isEmpty ? "" : " " + argument),
                     route: .command(route, argument: argument))
    }

    func showScreen(in session: String, while stillHere: @escaping @MainActor (String) -> Bool, sent: @escaping @MainActor () -> Void) {
        let draft = composerDraft(for: session)
        if let hold = sendHold(chatPendingAttachments[session] ?? [], to: session) { return draft.notes.show(hold) }
        draft.remark = nil
        let capture = UUID()
        chatCapturing[capture] = submission(in: session)
        let held = hands[session].reserve()
        Task { @MainActor in
            defer {
                let files = chatCapturing.removeValue(forKey: capture)?.snapshot.attachments ?? []
                self.picture.release(Set(files.filter { $0.local != nil }.map(\.id)))
                releaseAttachmentFailures()
            }
            do {
                let picture = try ChatAttachmentTypeResolver.admittedAttachment(
                    try await client.act(.captureScreen), warning: { draft.notes.show($0) })
                guard let submitted = chatCapturing[capture] else { return self.picture.release([picture.id]) }
                guard stillHere(submitted.snapshot.session) else {
                    self.picture.release([picture.id])
                    composerDraft(for: submitted.snapshot.session).remark = "You left before I had the picture, so I sent nothing."
                    return
                }
                sendComposer(submitted, holding: held, adding: [picture], text: ChatTranscriptPresentation.hasVisibleText(submitted.snapshot.text)
                    ? nil : "Look at this screenshot and tell me what you see.")
                sent()
            } catch { draft.notes.show(error.localizedDescription) }
        }
    }

    @discardableResult
    func inSendOrder<Value: Sendable>(in place: String, _ act: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let earlier = chatSendTails[place]?.task
        let tail = UUID()
        let sending = Task<Value, Never> { @MainActor in
            await earlier?.value
            let result = await act()
            if let home = chatSendTails.first(where: { $0.value.id == tail })?.key { chatSendTails[home] = nil }
            return result
        }
        chatSendTails[place] = (tail, Task { _ = await sending.value })
        return sending
    }

    @discardableResult
    private func deliver(_ message: SentMessage, in place: String) -> Task<(any Error)?, Never> {
        let opening = chatPlaces[message.origin ?? place]?.opening
        let choice = reserveSlashChoice(message, in: place)
        return inSendOrder(in: place) { [self] in
            var refusal: String?
            var refused: (any Error)?
            var waits = false
            wait(message.id, nil)
            do {
                if let choice {
                    let saved = try await choice.value
                    composerDraft(for: saved.session).notes.show(saved.words)
                } else { try await carry(message, to: openedConversation(message.origin ?? place, by: opening)) }
            } catch {
                refused = error
                let unknown = (error as? WireFailure)?.effects == .unknown
                waits = client.bodyLeft && isSending(message.id) && message.waitsForBody(told: unknown)
                if !waits { setFailureStatus(error, action: "send your message") }
                refusal = (unknown ? "I can’t tell whether this went. " : "Didn’t go. ") + error.localizedDescription
            }
            if waits { wait(message.id, true) } else { settle(message, from: place, refusal: refusal) }
            return refused
        }
    }

    private func wait(_ id: String, _ waits: Bool?) {
        guard let at = whereSent(id), chatSent[at.place]?[at.index].waits != waits else { return }
        chatSent[at.place]?[at.index].waits = waits
        picture.keepWords(in: at.place)
    }

    private func carry(_ message: SentMessage, to session: String) async throws {
        switch message.route {
        case .conversation:
            if message.whileSelected { chatAsked[message.id] = (session, false) }
            let accepted = try await submitChat(message.text, attachments: message.attachments, session: session, whileSelected: message.whileSelected,
                                                messageID: message.id, inHand: message.inHand,
                                                cardShown: message.cardShown, viewpoint: message.viewpoint)
            if message.whileSelected { chatAsked[message.id] = (session, true) }
            follow(message) {
                $0?.session = accepted.session
                $0?.turn = accepted.turn
            }
        case .contact(let contact):
            _ = try await client.act(.sendContactMessage(ContactSendRequest(
                contact: contact, text: message.text.trimmingCharacters(in: .whitespacesAndNewlines), session: session.isEmpty ? nil : session, messageID: message.id))).confirmedCommit()
        case .command(let route, let argument):
            if let said = try await performSlashMutation(route, argument: argument, session: session) {
                composerDraft(for: session).notes.show(said)
            }
        }
    }

    private func whereSent(_ id: String) -> (place: String, index: Int)? {
        for (place, sent) in chatSent {
            if let index = sent.firstIndex(where: { $0.id == id }) { return (place, index) }
        }
        return nil
    }

    private func settle(_ message: SentMessage, from place: String, refusal: String?) {
        follow(message) { $0?.refused = refusal != nil }
        let at = whereSent(message.id)
        guard let refusal else {
            if message.route == .conversation, let sent = askBar.values.first(where: { $0.message == message.id }) {
                follow(message) { $0?.accepted = true }
                hearEnd(in: sent.session, message: message.id, turn: sent.turn)
            }
            guard let at else { return }
            if message.route == .conversation, chatSpoken[at.place] != nil { chatAccepted[at.place] = message.submittedAt }
            if message.isShown, chatSentAfter.keys.contains(message.id) { chatSent[at.place]?[at.index].standing = .accepted }
            else { forgetSent(message.id) }
            picture.keepWords(in: at.place)
            return
        }
        var refused = message
        if let at, let standing = chatSent[at.place]?.remove(at: at.index) { refused = standing }
        refused.standing = .refused(refusal)
        var home = at?.place ?? place
        var index = at?.index ?? .max
        if home.isEmpty, !activeChatSessionId.isEmpty {
            home = activeChatSessionId
            index = .max
            chatSentAfter.removeValue(forKey: message.id)
        }
        let standing = chatSent[home]?.count ?? 0
        chatSent[home, default: []].insert(refused, at: min(index, standing))
        if chatSpoken[home] == nil { chatSpoken[home] = message.submittedAt }
        picture.keepWords(in: home)
    }

    func sentAnchor(_ id: String, known: @autoclosure () -> Set<String>?) -> Set<String>? {
        if let drawn = chatSentAfter[id] ?? nil { return drawn }
        let now = known()
        chatSentAfter.updateValue(now, forKey: id)
        return now
    }

    func sentStands(_ ids: Set<String>) {
        for id in ids {
            if let at = whereSent(id), chatSent[at.place]?[at.index].standing == .accepted { forgetSent(id) }
        }
    }

    private func forgetSent(_ id: String) {
        guard let at = whereSent(id) else { return }
        chatSent[at.place]?.remove(at: at.index)
        chatSentAfter.removeValue(forKey: id)
        if chatAccepted[at.place] == nil, chatSent[at.place]?.isEmpty != false { chatSpoken[at.place] = nil }
        releaseAttachmentFailures()
    }

    func resolveSent(_ id: String, by act: SentMessageAct) {
        guard let at = whereSent(id), let message = chatSent[at.place]?[at.index], !message.isGoing else { return }
        switch act {
        case .sendAgain: sendAgain(message, at: at)
        case .edit: edit(message, at: at)
        case .remove:
            if let id = message.bannerID { letGoReply(id) }
            follow(message) { $0 = nil }
            forgetSent(id)
        }
    }

    func letGoReply(_ id: UUID) {
        Task {
            do { try await client.act(.letGoReply(id)).checkedAcknowledgement() }
            catch { setFailureStatus(error, action: "let go of your reply") }
        }
    }

    private func follow(_ message: SentMessage, _ change: (inout AskBarSent?) -> Void) {
        for (place, sent) in askBar where sent.message == message.id { change(&askBar[place]) }
    }

    private func hearEnd(in session: String, message: String, turn: String?) {
        messageFollowers[message] = Task { [weak self, client] in
            defer {
                self?.messageFollowers[message] = nil
                self?.picture.keepWords(in: session)
            }
            var known = turn
            do {
                while !Task.isCancelled {
                    let reply = try await client.act(.followMessage(session: session, message: message, after: known))
                    guard let self, !Task.isCancelled else { return }
                    if case .failed(let failure) = reply { throw failure }
                    guard case .messageTurn(let reader, let end, let answer, let issue) = reply, end != nil || reader != known else {
                        throw self.chatProtocolFailure("the turn that took your message.")
                    }
                    for (place, sent) in self.askBar where sent.message == message {
                        var next = sent
                        next.turn = reader ?? known
                        next.answer = answer
                        next.answerIssue = issue
                        next.end = end
                        self.askBar[place] = next
                    }
                    if end != nil { return }
                    known = reader
                }
            } catch {
                guard let self, !Task.isCancelled, !client.bodyLeft else { return }
                for (place, sent) in self.askBar where sent.message == message { self.askBar[place]?.end = .outcomeUnknown }
                self.setFailureStatus(error, action: "follow your message")
            }
        }
    }

    private func sendAgain(_ refused: SentMessage, at: (place: String, index: Int)) {
        if refused.standing == .aside, refused.route == .conversation,
           ChatSlashCommandRouting.decide(text: refused.text, supportsDispatch: true) != .sendAsMessage {
            edit(refused, at: at)
            return
        }
        if refused.route == .command(.new, argument: "") {
            forgetSent(refused.id)
            picture.keepWords(in: at.place)
            startConversation()
            return
        }
        if let hold = sendHold(refused.attachments, to: at.place) {
            chatSent[at.place]?[at.index].standing = .refused("Not sent yet. " + hold)
            return
        }
        var message = refused
        message.standing = .sending
        message.submittedAt = Date()
        if message.origin?.isEmpty == true { message.origin = activeChatSessionId }
        follow(message) { $0 = following(message, in: at.place) }
        chatSentAfter.removeValue(forKey: message.id)
        chatSent[at.place]?.remove(at: at.index)
        let sent = post(message, in: at.place)
        if let id = message.bannerID {
            Task { if await sent.value == nil { letGoReply(id) } }
        }
    }

    private func edit(_ message: SentMessage, at: (place: String, index: Int)) {
        let place = at.place
        let draft = composerDraft(for: place)
        if draft.settleDictation(owner: UUID(), then: { self.resolveSent(message.id, by: .edit) }) { return }
        follow(message) { $0 = nil }
        if case .contact(let contact) = message.route, contact.hasPrefix("bot:") { askedAboutHelpers.remove(String(contact.dropFirst(4))) }
        let now = submission(in: place)
        chatPendingAttachments[place] = message.attachments
        let setsAside = draft.hasVisibleText || !now.snapshot.attachments.isEmpty
        if setsAside {
            var route = message.route
            if case .command = route { route = .conversation }
            let aside = SentMessage(text: now.snapshot.text, attachments: now.snapshot.attachments, clips: now.clips, route: route,
                                    origin: origin(of: route), inHand: hands[place].thing, offer: now.offer, standing: .aside)
            if let anchor = chatSentAfter.removeValue(forKey: message.id) { chatSentAfter.updateValue(anchor, forKey: aside.id) }
            chatSent[place]?[at.index] = aside
        } else { forgetSent(message.id) }
        if setsAside || message.inHand != nil { hands[place].take(message.inHand) }
        draft.take(message.text, clips: message.clips, offer: message.offer)
        if let id = message.bannerID { picture.editedReply(id, in: place) }
    }

    func setAside(_ submission: ComposerSubmission, holding held: InHand?, in session: String) {
        let words = submission.snapshot
        guard ChatTranscriptPresentation.hasVisibleText(words.text) || !words.attachments.isEmpty else { return }
        chatSent[session, default: []].append(SentMessage(text: words.text, attachments: words.attachments, clips: submission.clips, inHand: held, offer: submission.offer, standing: .aside))
        if chatSpoken[session] == nil { chatSpoken[session] = Date() }
        picture.keepWords(in: session)
    }

    func moveHeldLines(from place: String, to session: String) {
        guard let held = chatSent[place]?.filter({ !$0.isGoing }), !held.isEmpty else { return }
        chatSent[place]?.removeAll { !$0.isGoing }
        for message in held { chatSentAfter.removeValue(forKey: message.id) }
        chatSent[session, default: []] += held
        if chatSpoken[session] == nil { chatSpoken[session] = held.last?.submittedAt }
    }

    func moveConversation(from place: String, to session: String) {
        if let sent = chatSent.removeValue(forKey: place) { chatSent[session, default: []] += sent }
        for (line, sent) in chatSent {
            for index in sent.indices where sent[index].origin == place { chatSent[line]?[index].origin = session }
        }
        if let moving = chatSendTails.removeValue(forKey: place) {
            if let standing = chatSendTails[session]?.task {
                chatSendTails[session] = (moving.id, Task { await standing.value; await moving.task.value })
            } else { chatSendTails[session] = moving }
        }
        if let spoken = chatSpoken.removeValue(forKey: place) { chatSpoken[session] = max(spoken, chatSpoken[session] ?? spoken) }
        if let accepted = chatAccepted.removeValue(forKey: place) { chatAccepted[session] = max(accepted, chatAccepted[session] ?? accepted) }
        for (page, sent) in askBar where sent.session == place { askBar[page]?.session = session }
        for (id, capture) in chatCapturing where capture.snapshot.session == place { chatCapturing[id]?.snapshot.session = session }
        moveDraft(from: place, to: session)
    }

    func shownStop(in session: String) -> (() -> Void)? {
        guard turnPart("isRunning", for: session, { $0?.isRunning == true }) else { return nil }
        let turn = turnPart("turnID", for: session) { $0?.turnID }
        return { self.stopTurn(turn, in: session) }
    }

    func stopContact(_ stop: FaceContactThreadCommand, in place: String) {
        guard case .stop(let contact, let record) = stop else { return }
        Task { @MainActor in
            do { _ = try await client.act(.stopContactMessage(contact: contact, record: record)).checkedCommit() }
            catch { composerDraft(for: place).notes.show(error.localizedDescription) }
        }
    }
}
