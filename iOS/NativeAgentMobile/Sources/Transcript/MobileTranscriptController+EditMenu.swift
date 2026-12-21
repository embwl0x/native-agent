import NativeAgentShared
import UIKit
// Blueprint: | `MobileTranscriptController+EditMenu.swift` | The phone transcript's edit menu: copy code, copy a message as text or Markdown, read aloud and answer again |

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
            ours.append(UIAction(title: "Copy message", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyMessage(message.id.uuidString)
            })
            ours.append(UIAction(title: "Copy as Markdown", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.copyMarkdown(spansBlocks ? range : nil, message: message)
            })
            if message.role == .assistant, actions.canReadAloud {
                if actions.isReading {
                    ours.append(UIAction(title: "Stop reading", image: UIImage(systemName: "speaker.slash")) { [weak self] _ in
                        self?.actions.stopReading()
                    })
                } else {
                    ours.append(UIAction(title: "Read aloud", image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
                        self?.actions.readAloud(message.text)
                    })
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

    private func messageRange(_ id: String) -> NSRange? {
        guard let first = shown.blocks.firstIndex(where: { $0.messageID == id && actionable($0) != nil }),
              let last = shown.blocks.lastIndex(where: { $0.messageID == id && actionable($0) != nil }) else { return nil }
        return NSRange(location: start(first), length: start(last) + lengths[last] - start(first))
    }

    private func copyMessage(_ id: String) {
        guard let range = messageRange(id), let text = text(for: [range], markdown: false) else { return }
        UIPasteboard.general.string = text
        SystemToastCenter.shared.push(success: "Copied")
    }

    private func copyMarkdown(_ range: NSRange?, message: ChatMessage) {
        guard let markdown = (range ?? messageRange(message.id.uuidString)).flatMap({ text(for: [$0], markdown: true) }) else { return }
        UIPasteboard.general.string = markdown
        SystemToastCenter.shared.push(success: "Copied as Markdown")
    }
}
