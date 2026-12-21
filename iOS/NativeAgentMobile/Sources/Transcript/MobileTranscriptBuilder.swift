import Foundation
import NativeAgentShared
import QuartzCore
import Synchronization
import UIKit

// Blueprint: | `MobileTranscriptBuilder.swift` | Off-main phone rows, the window of them a reader holds, and door inputs; which own bubbles name their device, each own message's sending state as its own line; Shared press and display feed |

struct MobileTranscriptRow: TranscriptRow, Hashable {
    let id: String
    let role: String
    let content: String
    let createdAt: String
    let runId: String?
    let source: String?
    let metadata: ChatMessageMetadata?
    let face: TranscriptRowFace?
    let isLocal: Bool

    init(_ record: ChatMessageRecord, message: ChatMessage?) {
        id = message?.id.uuidString ?? Self.key(record.id)
        role = record.role
        content = message?.text ?? record.content
        createdAt = record.createdAt
        runId = record.runId
        source = record.source
        metadata = record.metadata
        face = record.face
        isLocal = false
    }

    init(_ message: ChatMessage) {
        id = message.id.uuidString
        role = message.role.rawValue
        content = message.text
        createdAt = ""
        runId = message.runId
        source = nil
        if message.attachments.isEmpty {
            metadata = nil
        } else {
            var metadata = ChatMessageMetadata()
            metadata.attachments = message.attachments.map {
                PersistedAttachment(id: $0.id, type: $0.type, mime: $0.mime ?? "", name: $0.name, byteSize: Int64($0.byteSize ?? 0))
            }
            self.metadata = metadata
        }
        face = nil
        isLocal = true
    }

    static func key(_ recordID: String) -> String {
        (UUID(uuidString: recordID) ?? TranscriptMessageID.derived(recordID)).uuidString
    }

    static func rows(records: [ChatMessageRecord], messages: [ChatMessage]) -> [MobileTranscriptRow] {
        var recordAt: [String: Int] = [:]
        for (index, record) in records.enumerated() {
            let recordKey = key(record.id)
            if recordAt[recordKey] == nil { recordAt[recordKey] = index }
        }
        let lastSent = messages.lastIndex { recordAt[$0.id.uuidString] != nil }
        var out: [MobileTranscriptRow] = []
        out.reserveCapacity(records.count + messages.count)
        var next = 0
        func flush(to end: Int) {
            while next < end {
                let record = records[next]
                if record.role != "user", record.role != "assistant", record.interactionJSON == nil {
                    out.append(MobileTranscriptRow(record, message: nil))
                }
                next += 1
            }
        }
        for (position, message) in messages.enumerated() {
            if let at = recordAt[message.id.uuidString] {
                if at >= next { flush(to: at); next = at + 1 }
                out.append(MobileTranscriptRow(records[at], message: message))
            } else {
                if lastSent.map({ position > $0 }) ?? true { flush(to: records.count) }
                out.append(MobileTranscriptRow(message))
            }
        }
        flush(to: records.count)
        return out
    }
}

struct MobileTranscriptInput: Sendable, Equatable {
    var sessionKey: String
    var messages: [ChatMessage]
    var records: [ChatMessageRecord]
    var liveMessageID: UUID?
    var waitingLine: String
    var ownStates: [UUID: OwnMessageState] = [:]
    var approvals: [ApprovalRequest]
    var inboxFace: PartFaceSnapshot?
    var exchanges: [OtherRoomExchange]
    var cardsAvailable: Bool
    var canLoadOlder: Bool
    var isLoadingHistory: Bool
    var expired: Set<UUID>
    var retries: [UUID: UUID]
    var sendsEnabled: Bool

    var isEmpty: Bool {
        records.isEmpty && messages.isEmpty && !approvals.contains { ConversationApprovals.waitsOnYou($0) }
    }
}

enum MobileTranscriptPreparation {
    private static let log = ModuleLog(category: "MobileTranscriptPress")
    private static let decodedCards = Mutex<[String: PartFace.Row]>([:])
    static let phoneTag = TranscriptRowFace.Tag(symbol: "iphone", label: "iPhone", automated: false)
    struct Prepared: Sendable {
        var input: TranscriptPressInput<MobileTranscriptRow>
        var attachments: TranscriptAttachmentData
        var messages: [String: ChatMessage]
        var lastAssistantID: String?
        var held: Set<String>
        var heldRows: Int
        var tailRow: String?
    }

    @concurrent nonisolated
    static func prepare(_ input: MobileTranscriptInput, openingParagraphs: Int, rowLimit: Int, holding earlier: Set<String>) async -> Prepared {
        let all = MobileTranscriptRow.rows(records: input.records, messages: input.messages)
        var asked: [String: String] = [:]
        for record in input.records where record.face?.asks == true {
            if let matter = record.askedMatter { asked[MobileTranscriptRow.key(record.id)] = matter }
        }
        let waitingApprovals = input.approvals.filter { ConversationApprovals.waitsOnYou($0) }.map(\.id)
        let owedMatters = waitingApprovals.filter { !asked.values.contains($0) }
        var inbox: [String: PartFace.Row] = [:]
        var waiting: Set<String>?
        if let face = input.inboxFace?.drawnFace {
            for row in face.sections.flatMap(\.rows) { inbox[row.id] = row }
            waiting = Set(face.sections.filter { ["waiting", "went-wrong"].contains($0.id) }.flatMap(\.rows).map(\.id))
        }
        let start = windowStart(all, input: input, rowLimit: rowLimit, held: earlier, asked: asked,
                                outstanding: Set(waitingApprovals).union(waiting ?? []))
        for matter in owedMatters { asked[matter] = matter }
        let rows = start > 0 ? Array(all[start...]) : all
        let held = Set(rows.map(\.id))
        let firstHeld = input.messages.lastIndex { !held.contains($0.id.uuidString) }.map { $0 + 1 } ?? input.messages.startIndex
        let shown = input.messages[firstHeld...]
        log("press.prepare rows=%ld held=%ld", all.count, rows.count)
        let known = decodedCards.withLock { $0 }
        var decoded: [String: PartFace.Row] = [:]
        var cardFaces: [String: PartFace.Row] = [:]
        for record in input.records {
            guard let json = record.cardFaceJSON else { continue }
            if let card = decoded[json] ?? known[json] {
                decoded[json] = card
                cardFaces[card.id] = card
                continue
            }
            do {
                let card = try JSONDecoder().decode(PartFace.Row.self, from: Data(json.utf8))
                decoded[json] = card
                cardFaces[card.id] = card
            } catch { log("press.card unreadable row=%@", record.id) }
        }
        decodedCards.withLock { $0 = decoded }
        var messages: [String: ChatMessage] = [:]
        for message in shown { messages[message.id.uuidString] = message }
        var after: [String: [TranscriptBlock]] = [:]
        for message in shown {
            let id = message.id.uuidString
            if let state = input.ownStates[message.id] { after[id, default: []].append(stateBlock(id: id, state: state)) }
            if input.expired.contains(message.id) {
                after[id, default: []].append(actionBlock(id: "\(id)@send-now", messageID: id, label: "Send now",
                                                          link: input.sendsEnabled ? .sendNow(message.id) : nil))
            }
            if message.textExtent == .snapshotExcerpt {
                after[id, default: []].append(actionBlock(id: "\(id)@whole", messageID: id, label: "Show the whole message",
                                                          link: input.isLoadingHistory ? nil : .wholeMessage(message.id)))
            }
            if !message.isStreaming, let queued = input.retries[message.id] {
                after[id, default: []].append(actionBlock(id: "\(id)@retry", messageID: id, label: "Retry send",
                                                          link: input.sendsEnabled ? .retrySend(queued) : nil))
            }
        }
        let older = input.canLoadOlder && start == 0 ? [actionBlock(id: "older", messageID: "older",
                                                      label: input.isLoadingHistory ? "Loading earlier messages…" : "Load earlier messages",
                                                      link: input.isLoadingHistory ? nil : .olderHistory)] : []
        let owed = owedMatters.map { matter in
            TranscriptBlock(id: TranscriptBlockID.approval(matter), messageID: TranscriptBlockID.approval(matter), role: "system",
                            kind: .attachment(.approval(rowID: matter)), source: "", lead: .message, foldGroup: nil)
        }
        let data = TranscriptAttachmentData(messages: messages,
            rowContent: Dictionary(rows.map { ($0.id, $0.content) }, uniquingKeysWith: { _, latest in latest }),
            asked: asked, inbox: inbox, cards: cardFaces, waiting: waiting)
        let cards = input.cardsAvailable ? messages.compactMapValues { $0.matter.map { [$0] } } : [:]
        let phoneOnly = isPhoneOnly(all)
        let pressed = TranscriptPressInput(
            session: input.sessionKey, presentation: "phone", groups: TranscriptGrouping.groups(rows), exchanges: input.exchanges,
            cards: cards, faceEpoch: phoneOnly ? "phone" : "", face: { row in
                var face: TranscriptRowFace
                if row.isLocal { face = .plain(row) }
                else if let carried = row.face { face = carried }
                else {
                    return TranscriptRowFace(seat: .left,
                        words: "Presentation unavailable for Mac row \(row.id). Reopen the conversation to inspect its sync status.\n\n" + row.content,
                        quiet: true, failed: true)
                }
                guard face.seat == .right else { return face }
                if phoneOnly, face.tag == MobileTranscriptPreparation.phoneTag { face.tag = nil }
                if !phoneOnly, row.isLocal { face.tag = MobileTranscriptPreparation.phoneTag }
                return face
            },
            wanted: { _ in },
            door: TranscriptDoor(leading: older, after: after, trailing: owed,
                                 live: input.liveMessageID.map { .init(rowID: $0.uuidString, waiting: input.waitingLine) }),
            liveID: input.liveMessageID?.uuidString,
            liveText: input.liveMessageID.flatMap { messages[$0.uuidString]?.text },
            openingParagraphs: openingParagraphs,
            useCarriedWords: true,
            hasEarlierMessages: start > 0,
            pageRows: rowLimit
        )
        let live = input.liveMessageID.flatMap { id in rows.last { $0.id == id.uuidString } }
        let tailRow = live.flatMap { row in
            row.metadata?.attachments?.isEmpty != false && pressed.face(row).seat == .left ? row.id : nil
        }
        return Prepared(input: pressed, attachments: data, messages: messages,
                        lastAssistantID: input.messages.last { $0.role == .assistant }?.id.uuidString,
                        held: held, heldRows: rows.count, tailRow: tailRow)
    }

    static func windowStart(_ rows: [MobileTranscriptRow], input: MobileTranscriptInput, rowLimit: Int, held: Set<String>,
                            asked: [String: String], outstanding: Set<String>) -> Int {
        var acts = Set(input.ownStates.keys.map(\.uuidString))
        acts.formUnion(input.expired.map(\.uuidString))
        acts.formUnion(input.retries.keys.map(\.uuidString))
        acts.formUnion(asked.filter { outstanding.contains($0.value) }.keys)
        for message in input.messages {
            if let matter = message.matter, outstanding.contains(matter) { acts.insert(message.id.uuidString) }
        }
        let latest = TranscriptGrouping.windowStart(rows, limit: rowLimit, anchors: [input.liveMessageID?.uuidString])
        let kept = rows[..<latest].firstIndex { held.contains($0.id) || acts.contains($0.id) } ?? latest
        return TranscriptGrouping.runStart(rows, at: kept)
    }

    static func isPhoneOnly(_ rows: [MobileTranscriptRow]) -> Bool {
        rows.allSatisfy { row in
            row.role != "user" || row.isLocal || (row.face?.seat == .right && row.face?.tag == phoneTag)
        }
    }

    static let stateSuffix = "@state", troubleSuffix = "@state-trouble"

    static func stateBlock(id: String, state: OwnMessageState) -> TranscriptBlock {
        TranscriptBlock(id: id + (state.isTrouble ? troubleSuffix : stateSuffix), messageID: id, role: "system",
                        kind: .reply(runs: [TranscriptRun(text: state.line)], ink: .quiet), source: state.line, lead: .paragraph, foldGroup: nil)
    }

    static func paragraph(_ block: TranscriptBlock, renderer: TranscriptRenderer, day: Date) throws -> TranscriptRenderedParagraph {
        var paragraph = try renderer.prepared(block, relativeTo: day)
        let trouble = block.id.hasSuffix(troubleSuffix)
        guard trouble || block.id.hasSuffix(stateSuffix) else { return paragraph }
        func flushRight(_ text: AttributedString, ink: UIColor?) throws -> AttributedString {
            let ns = NSMutableAttributedString(attributedString: try NSAttributedString(text, including: TranscriptAttributes.self))
            let whole = NSRange(location: 0, length: ns.length)
            ns.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
                let style = NSMutableParagraphStyle()
                if let rendered = value as? NSParagraphStyle { style.setParagraphStyle(rendered) }
                style.alignment = .right
                ns.addAttribute(.paragraphStyle, value: style, range: range)
            }
            if let ink { ns.addAttribute(.foregroundColor, value: ink, range: whole) }
            return try AttributedString(ns, including: TranscriptAttributes.self)
        }
        paragraph.body = try flushRight(paragraph.body, ink: trouble ? TranscriptInk.trouble : nil)
        paragraph.separator = try flushRight(paragraph.separator, ink: nil)
        paragraph.hidden = try flushRight(paragraph.hidden, ink: nil)
        return paragraph
    }

    static func actionBlock(id: String, messageID: String, label: String, link: TranscriptLink?) -> TranscriptBlock {
        do {
            return TranscriptBlock(id: id, messageID: messageID, role: "system",
                                   kind: .reply(runs: [TranscriptRun(text: label, bold: link != nil, link: try link?.url)], ink: .quiet),
                                   source: label, lead: .paragraph, foldGroup: nil)
        } catch {
            let failure = "\(label) unavailable: \(error.localizedDescription)"
            return TranscriptBlock(id: id, messageID: messageID, role: "system",
                                   kind: .reply(runs: [TranscriptRun(text: failure)], ink: .quiet),
                                   source: failure, lead: .paragraph, foldGroup: nil)
        }
    }
}

@MainActor
final class MobileTranscriptPress {
    static let shared = MobileTranscriptPress()
    let press: TranscriptPress<MobileTranscriptRow>
    let face: FaceFeed

    private init() {
        let source = FaceFeedSource()
        let frames = MobileTranscriptFrames()
        press = TranscriptPress(feed: source)
        face = FaceFeed(source: source) { await frames.next() }
    }
}

@MainActor
private final class MobileTranscriptFrames: NSObject {
    private var link: CADisplayLink?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func next() async {
        await withCheckedContinuation { waiter in
            waiters.append(waiter)
            if link == nil {
                let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            link?.isPaused = false
        }
    }

    @objc private func frame(_ sender: CADisplayLink) {
        sender.isPaused = true
        let ready = waiters
        waiters = []
        for waiter in ready { waiter.resume() }
    }
}
