import NativeAgentShared
import UIKit
// Blueprint: | `MobileTranscriptController+EditMenu.swift` | The phone transcript's edit menu: reply to selected words or a saved answer, copy code, copy a message as text or Markdown, read aloud and answer again, with reading, stop and a single spoken response to a saved reply for VoiceOver |

extension MobileTranscriptController {
    private func actionable(_ block: TranscriptBlock) -> ChatMessage? {
        guard block.allowsMessageActions else { return nil }
        if case .attachment = block.kind { return nil }
        guard block.role != "system" else { return nil }
        return message(block.messageID)
    }

    private func message(_ id: String) -> ChatMessage? {
        guard var message = messages[id] else { return nil }
        if let live, live.messageID == id { message.text = live.target }
        return message
    }

    func replyActions() -> [UIAccessibilityCustomAction] {
        guard isSeen, let sessionKey else { return [] }
        if actions.isReading {
            return [UIAccessibilityCustomAction(name: "Stop reading") { [weak self] _ in
                guard let self, isSeen, self.sessionKey == sessionKey, actions.isReading else { return false }
                actions.stopReading()
                return true
            }]
        }
        let line = VoiceLine.shared
        if line.phase == .held, let take = line.take {
            return [UIAccessibilityCustomAction(name: PhoneVoiceAttributes.Operation.finish.label) { [weak self, weak take] _ in
                guard let self, isSeen, self.sessionKey == sessionKey, let take, line.take === take, line.phase == .held else { return false }
                line.finish()
                return true
            }]
        }
        let box = PhoneRoom.shared.composer
        let destination = line.operation == nil && line.permission == nil && !ChatSample.isOn && box?.ready == true ? box?.destination() : nil
        guard actions.canReadAloud || destination != nil else { return [] }
        let targets = readingActions(above: readingBottom) { id in
            guard let reply = self.messages[id] else { return false }
            return reply.savedID != nil && !reply.isStreaming && reply.matter == nil && (destination != nil || reply.text.trimmedNonEmpty != nil)
        }
        var result: [UIAccessibilityCustomAction] = []
        for (index, target) in targets.enumerated() {
            let id = target.id
            func action(_ name: String, continuing: Bool) -> UIAccessibilityCustomAction {
                UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, isSeen, let reply = messages[id], reply.savedID != nil, !reply.isStreaming else { return false }
                    return readReply(id, in: sessionKey, continuing: continuing)
                }
            }
            if let box, let destination, let reply = messages[id], let held = replyTarget(reply, in: sessionKey),
               box.draft.inHand == nil || box.draft.inHand == held {
                let name = targets.count == 1 ? "Say one message" : "Say one message in reply to \(index + 1) of \(targets.count)"
                result.append(UIAccessibilityCustomAction(name: name) { [weak self, weak box] _ in
                    guard let self, isSeen, self.sessionKey == sessionKey, ChatStore.shared.shownConversation == sessionKey,
                          let box, box === PhoneRoom.shared.composer, box.stillShowing(destination), box.ready, let current = messages[id],
                          replyTarget(current, in: sessionKey) == held else { return false }
                    return line.sayOneMessage(from: box, replyingTo: held)
                })
            }
            guard actions.canReadAloud, messages[id]?.text.trimmedNonEmpty != nil else { continue }
            result.append(action(target.name, continuing: false))
            if let message = messages[id], actions.canContinue(message) {
                let name = targets.count == 1 ? "Continue reading" : "Continue reading reply \(index + 1) of \(targets.count)"
                result.append(action(name, continuing: true))
            }
        }
        return result
    }

    @discardableResult
    private func readReply(_ id: String, in session: String, continuing: Bool = false) -> Bool {
        guard sessionKey == session, session == ChatStore.shared.shownConversation, actions.canReadAloud,
              !actions.isReading, let reply = message(id), reply.role == .assistant else { return false }
        return actions.readAloud(reply, continuing)
    }

    private func replyTarget(_ message: ChatMessage, in session: String) -> InHand? {
        guard let id = message.savedID, message.role == .assistant, message.matter == nil, !message.isStreaming else { return nil }
        return InHand(.message, line: InHand.line(message.text), message: id, session: session)
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let position = block(atCharacter: range.location), position < shown.blocks.count else {
            return UIMenu(children: suggestedActions)
        }
        let target = shown.blocks[position]
        let spansBlocks = range.length > 0 && block(atCharacter: NSMaxRange(range) - 1) != position
        var ours: [UIMenuElement] = []
        if case .code(_, let text) = target.kind {
            ours.append(UIAction(title: "Copy code", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = text.replacingOccurrences(of: "\u{2028}", with: "\n")
            })
        }
        if let message = actionable(target) {
            if let sessionKey, let answer = replyTarget(message, in: sessionKey) {
                let arrow = UIImage(systemName: TranscriptDirection.rightToLeft ? "arrowshape.turn.up.right" : "arrowshape.turn.up.left")
                func reply(_ title: String, to held: InHand) -> UIAction {
                    UIAction(title: title, image: arrow) { _ in
                        guard ChatStore.shared.shownConversation == sessionKey else { return }
                        PhoneRoom.shared.ask(.about(held))
                    }
                }
                if var held = selection(range, inAnswer: target.messageID) {
                    held.message = answer.message
                    held.session = sessionKey
                    held.line = InHand.line(held.line)
                    ours.append(reply("Reply to selection", to: held))
                }
                ours.append(reply("Reply", to: answer))
            }
            ours.append(UIAction(title: "Copy message", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyMessage(message.id.uuidString)
            })
            ours.append(UIAction(title: "Copy as Markdown", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.copyMessage(message.id.uuidString, markdown: true, selection: spansBlocks ? range : nil)
            })
            if let sessionKey, message.role == .assistant, actions.canReadAloud {
                if actions.isReading {
                    ours.append(UIAction(title: "Stop reading", image: UIImage(systemName: "speaker.slash")) { [weak self] _ in
                        self?.actions.stopReading()
                    })
                } else {
                    ours.append(UIAction(title: "Read aloud", image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
                        self?.readReply(message.id.uuidString, in: sessionKey)
                    })
                    if actions.canContinue(message) {
                        ours.append(UIAction(title: "Continue reading", image: UIImage(systemName: "play")) { [weak self] _ in
                            self?.readReply(message.id.uuidString, in: sessionKey, continuing: true)
                        })
                    }
                }
            }
            if let sessionKey, message.id.uuidString == lastAssistantID, actions.canRegenerate {
                ours.append(UIAction(title: "Answer again", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    self?.actions.regenerate(message.id, sessionKey)
                })
            }
        } else if spansBlocks {
            ours.append(UIAction(title: "Copy as Markdown", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                guard let markdown = self?.text(for: [range], markdown: true) else { return }
                UIPasteboard.general.string = markdown
            })
        }
        guard !ours.isEmpty else { return UIMenu(children: suggestedActions) }
        return UIMenu(children: [UIMenu(options: .displayInline, children: ours)] + suggestedActions)
    }

    func copyMessage(_ id: String, markdown: Bool = false, selection: NSRange? = nil) {
        guard let sessionKey, ChatStore.shared.shownConversation == sessionKey else { return }
        rowWindow.cancelSelection()
        if !markdown, selection == nil, !pageContains(id),
           let row = ConversationShelf.shared.room(sessionKey).records.last(where: { $0.mobileMessageID.uuidString == id && $0.role == "assistant" }),
           let words = TranscriptSaid.copyAnswer(row) {
            UIPasteboard.general.string = words
            SystemToastCenter.shared.push(success: "Copied")
            return
        }
        let ranges: [NSRange]
        if let selection {
            ranges = [selection]
        } else {
            if !documentComplete, printedRows == nil, oldestKnown?.messageID == id || newestKnown?.messageID == id {
                rowWindow.copy = { [weak self] in self?.copyMessage(id, markdown: markdown) }
                withWholeDocument()
                return
            }
            guard holdWholeMessage(id) else {
                SystemToastCenter.shared.push(info: "I couldn’t open that message to copy it.")
                return
            }
            ranges = shown.blocks.indices.compactMap { position in
                let block = shown.blocks[position]
                guard block.messageID == id, block.role != "system", block.allowsMessageActions else { return nil }
                return NSRange(location: start(position), length: lengths[position])
            }
        }
        guard let words = text(for: ranges, markdown: markdown) else {
            SystemToastCenter.shared.push(info: "I couldn’t find any text to copy in that message.")
            return
        }
        UIPasteboard.general.string = words
        SystemToastCenter.shared.push(success: markdown ? "Copied as Markdown" : "Copied")
    }
}
