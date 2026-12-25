import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Sent.swift` | The user's messages this window sent, each drawn after everything that stood in the conversation when it went, only while its own row is not there; what is said under one that did not go stands under its row once it has one |

extension TranscriptReaderCore {
    public struct Sent: Equatable {
        public let id: String
        public let after: Set<String>?
        public let words: [TranscriptRenderedParagraph]
        public let foot: [TranscriptRenderedParagraph]

        public init(id: String, after: Set<String>?, words: [TranscriptRenderedParagraph], foot: [TranscriptRenderedParagraph]) {
            (self.id, self.after, self.words, self.foot) = (id, after, words, foot)
        }
    }

    struct Trail {
        let paragraphs: [TranscriptRenderedParagraph]
        let length: Int
    }

    public func showSent(_ next: [Sent]) {
        defer { tellStanding() }
        guard next != sent else { return }
        let known = Dictionary(sent.flatMap { $0.words + $0.foot }.map { ($0.block.id, $0) }, uniquingKeysWith: { first, _ in first })
        var bodies: [String: NativeParagraph] = [:]
        do {
            for paragraph in next.flatMap({ $0.words + $0.foot }) {
                let id = paragraph.block.id
                if known[id] == paragraph, let made = sentBodies[id] { bodies[id] = made } else { bodies[id] = try nativeParagraph(paragraph) }
            }
        } catch {
            pressIssue("Your message could not be drawn: " + error.localizedDescription)
            return
        }
        let dropped = Set(sentBodies.keys).subtracting(bodies.keys).filter { !knows($0) }
        grown = false
        sent = next
        sentBodies = bodies
        standSent()
        forgetAttachments(dropped)
    }

    func standSent() {
        guard !owedTrails().isEmpty else { return }
        var first = shown.blocks.count
        keepingPlace(editStart: shown.blocks.count, removed: 0, inserted: 0) {
            content.performEditingTransaction { first = placeSent() }
            layOutDocument(fromBlock: first)
        }
        continueDocumentLayout()
        placeHostedViews()
    }

    func tellStanding() {
        let standing = Set(sent.map(\.id).filter { knowsMessage($0) })
        if !standing.isEmpty { sentStand(standing) }
    }

    func liftHead(through edits: [TranscriptParagraphEdit]) {
        guard let head = trails[""] else { return }
        let kept = shown.blocks.count - edits.reduce(0) { $0 + $1.removed }
        guard kept == 0 else { return }
        content.performEditingTransaction { storage.deleteCharacters(in: NSRange(location: 0, length: head.length)) }
        trails[""] = nil
        updateOffsets(from: 0)
    }

    func placeSent() -> Int {
        let owed = owedTrails().map { (at: index[$0.key] ?? -1, block: $0.key, paragraphs: $0.value) }.sorted { $0.at > $1.at }
        for trail in owed {
            let text = NSMutableAttributedString()
            var separator = shown.blocks.indices.contains(trail.at) ? native[trail.block]?.separator : nil
            for body in trail.paragraphs.compactMap({ sentBodies[$0.block.id] }) {
                if let separator { text.append(separator) }
                text.append(body.body)
                separator = body.separator
            }
            if trail.at < 0, !shown.blocks.isEmpty, text.length > 0, let separator { text.append(separator) }
            let from = trail.at < 0 ? 0 : start(trail.at) + lengths[trail.at]
            storage.replaceCharacters(in: NSRange(location: from, length: trails[trail.block]?.length ?? 0), with: text)
            trails[trail.block] = trail.paragraphs.isEmpty ? nil : Trail(paragraphs: trail.paragraphs, length: text.length)
        }
        guard let first = owed.last?.at else { return shown.blocks.count }
        updateOffsets(from: first + 1)
        return max(0, first)
    }

    private func owedTrails() -> [String: [TranscriptRenderedParagraph]] {
        guard !sent.isEmpty || !trails.isEmpty else { return [:] }
        var wanted = trails.mapValues { _ in [TranscriptRenderedParagraph]() }
        for message in sent {
            let stands = knowsMessage(message.id)
            let paragraphs = stands ? message.foot : message.words + message.foot
            guard !paragraphs.isEmpty, let block = place(after: stands ? [message.id] : message.after) else { continue }
            wanted[block, default: []] += paragraphs
        }
        return wanted.filter { $0.value != trails[$0.key]?.paragraphs ?? [] }
    }

    private func place(after messages: Set<String>?) -> String? {
        guard let messages else { return holdsEnd ? shown.blocks.last?.id ?? "" : nil }
        guard let stretch else { return shown.blocks.last { messages.contains($0.messageID) }?.id ?? "" }
        if let position = stretch.paragraphs.lastIndex(where: { messages.contains($0.block.messageID) }) {
            return stretch.held.contains(position) ? stretch.paragraphs[position].block.id : nil
        }
        return !missesStart && holdsStart ? "" : nil
    }

    func sentPlace(of blockID: String) -> (block: Int, characters: NSRange)? {
        guard sentBodies[blockID] != nil,
              let (key, trail) = trails.first(where: { $0.value.paragraphs.contains { $0.block.id == blockID } }) else { return nil }
        let at = index[key]
        return (at ?? 0, NSRange(location: at.map { start($0) + lengths[$0] } ?? 0, length: trail.length))
    }
}
