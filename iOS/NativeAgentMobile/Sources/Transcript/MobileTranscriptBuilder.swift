import Foundation
import NativeAgentShared
import QuartzCore
import Synchronization
import UIKit

// Blueprint: | `MobileTranscriptBuilder.swift` | Off-main phone rows, the window of them a reader holds, and door inputs; the pictures its rows show, decoded before the rows are drawn; which own bubbles name their device, each own message's sending state as its own line; Shared press and the display frames its steps are laid in; the views' last drawings read off the rows |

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
        if message.attachments.isEmpty, message.pendingHand == nil {
            metadata = nil
        } else {
            var metadata = ChatMessageMetadata()
            metadata.inHand = message.pendingHand
            metadata.attachments = message.attachments.map {
                PersistedAttachment(id: $0.id, type: $0.type, mime: $0.mime ?? "", name: $0.name, byteSize: Int64($0.byteSize ?? 0),
                                    utterance: $0.utterance, wordsBefore: $0.wordsBefore, shape: $0.shape, made: $0.made)
            }
            self.metadata = metadata
        }
        face = nil
        isLocal = true
    }

    func presented(phoneOnly: Bool) -> TranscriptRowFace {
        var drawn: TranscriptRowFace
        if isLocal { drawn = .plain(self) }
        else if let face { drawn = face }
        else { return TranscriptRowFace(seat: .left, words: content, quiet: true) }
        guard drawn.seat == .right else { return drawn }
        if phoneOnly, drawn.tag == MobileTranscriptPreparation.phoneTag { drawn.tag = nil }
        if !phoneOnly, isLocal { drawn.tag = MobileTranscriptPreparation.localTag }
        return drawn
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

struct MobileTranscriptInbox: Sendable, Equatable {
    var rows: [String: PartFace.Row] = [:]
    var waiting: Set<String>?

    init(_ face: PartFace? = nil, for matters: Set<String>? = nil) {
        guard let face else { return }
        waiting = []
        for section in face.sections {
            for row in section.rows where matters?.contains(row.id) ?? true {
                rows[row.id] = row
                if section.id == "waiting" || section.id == "went-wrong" { waiting?.insert(row.id) }
            }
        }
    }
}

struct MobileTranscriptInput: Sendable, Equatable {
    var sessionKey: String
    var opening: TranscriptQuietLine?
    var messages: [ChatMessage]
    var records: [ChatMessageRecord]
    var liveMessageID: UUID?
    var waitingLine: String
    var ownStates: [UUID: OwnMessageState] = [:]
    var since: TranscriptSince? = nil
    var doings: [AgentDoing] = []
    var waitingApprovals: Set<String>
    var inbox: MobileTranscriptInbox
    var canLoadOlder: Bool
    var hasNewer: Bool
    var isLoadingHistory: Bool
    var expired: Set<UUID>
    var retries: Set<UUID>
    var sendsEnabled: Bool

    var isEmpty: Bool { opening == nil && records.isEmpty && messages.isEmpty }
}

enum MobileTranscriptPreparation {
    private static let log = ModuleLog(category: "MobileTranscriptPress")
    private static let decoded = Mutex(Faces())

    struct Faces: Sendable {
        private var cards: [String: PartFace.Row] = [:]
        private var views: [String: [ViewDrawing]] = [:]

        mutating func read(_ record: ChatMessageRecord, into data: inout TranscriptAttachmentData, reusing known: Faces) throws {
            var cardError: (any Error)?
            if let json = record.cardFaceJSON {
                do {
                    let card = try cards[json] ?? known.cards[json] ?? JSONDecoder().decode(PartFace.Row.self, from: Data(json.utf8))
                    cards[json] = card
                    data.cards[card.id] = card
                } catch { cardError = error }
            }
            if let json = record.viewFacesJSON {
                let drawings = try views[json] ?? known.views[json] ?? JSONDecoder().decode([ViewDrawing].self, from: Data(json.utf8))
                views[json] = drawings
                for drawing in drawings { data.views[drawing.view.showing] = drawing }
            }
            if let cardError { throw cardError }
        }
    }

    private static let decodedPictures = Mutex<[TranscriptAttachmentData.Place: Picture]>([:])
    private static let picturesDecodedAhead = 12
    private struct Picture { let base64: String?; let image: UIImage; let isDecoded: Bool }
    static let phoneTag = TranscriptRowFace.Tag(symbol: "iphone", label: "iPhone", automated: false)
    static let localTag = TranscriptRowFace.Tag(symbol: PhoneDevice.symbol, label: PhoneDevice.name, automated: false)
    struct Prepared: Sendable {
        var input: TranscriptPressInput<MobileTranscriptRow>
        var attachments: TranscriptAttachmentData
        var lastAssistantID: String?
        var held: Set<String>
        var heldRows: Int
        var tailRow: String?
        var stands: TranscriptStands
    }

    @concurrent nonisolated
    static func prepare(_ input: MobileTranscriptInput, openingParagraphs: Int, rowLimit: Int, holding earlier: Set<String>) async -> Prepared {
        let all = MobileTranscriptRow.rows(records: input.records, messages: input.messages)
        let asked = questions(input.records)
        let start = windowStart(all, input: input, rowLimit: rowLimit, held: earlier, asked: asked,
                                outstanding: input.waitingApprovals.union(input.inbox.waiting ?? []))
        let rows = start > 0 ? Array(all[start...]) : all
        let held = Set(rows.map(\.id))
        let firstHeld = input.messages.lastIndex { !held.contains($0.id.uuidString) }.map { $0 + 1 } ?? input.messages.startIndex
        let shown = input.messages[firstHeld...]
        log("press.prepare rows=%ld held=%ld", all.count, rows.count)
        let knownPictures = decodedPictures.withLock { $0 }
        var pictures: [TranscriptAttachmentData.Place: Picture] = [:]
        for message in shown.reversed() {
            for (index, attachment) in message.attachments.enumerated() {
                let place = TranscriptAttachmentData.Place(message: message.id.uuidString, index: index)
                if let known = knownPictures[place], known.base64 == attachment.base64 { pictures[place] = known; continue }
                let isDecoded = pictures.count < picturesDecodedAhead
                guard let image = attachment.picture(decoded: isDecoded) else { continue }
                pictures[place] = Picture(base64: attachment.base64, image: image, isDecoded: isDecoded)
            }
        }
        decodedPictures.withLock { $0 = pictures }
        var messages: [String: ChatMessage] = [:]
        var after: [String: [TranscriptBlock]] = [:]
        for message in shown {
            let id = message.id.uuidString
            messages[id] = message
            if let state = input.ownStates[message.id] { after[id, default: []].append(stateBlock(id: id, state: state)) }
            if input.expired.contains(message.id) {
                after[id, default: []].append(actionBlock(id: "\(id)@send-now", messageID: id, label: "Send now",
                                                          link: input.sendsEnabled ? .sendNow(message.id) : nil))
            }
            if !message.isStreaming, input.retries.contains(message.id) {
                after[id, default: []].append(actionBlock(id: "\(id)@retry", messageID: id, label: "Retry send",
                                                          link: input.sendsEnabled ? .retrySend(message.id) : nil))
            }
        }
        let older = input.canLoadOlder && start == 0 ? [actionBlock(id: "older", messageID: "older",
                                                      label: input.isLoadingHistory ? "Loading earlier messages…" : "Load earlier messages",
                                                      link: input.isLoadingHistory ? nil : .olderHistory)] : []
        let came = MobileTranscriptSince.came(input.since, rows: rows, messages: messages, doings: input.doings,
                                                live: input.liveMessageID?.uuidString)
        for row in rows where row.role == "user" {
            if let under = row.face?.under { after[row.id, default: []] += under.flatMap(\.blocks) }
        }
        for (row, lines) in came.blocks { after[row, default: []] += lines }
        var data = TranscriptAttachmentData(messages: messages,
            rowContent: Dictionary(rows.map { ($0.id, $0.content) }, uniquingKeysWith: { _, latest in latest }),
            asked: asked, inbox: input.inbox, pictures: pictures.mapValues(\.image),
            undecoded: Set(pictures.filter { !$0.value.isDecoded }.keys))
        let known = decoded.withLock { $0 }
        var faces = Faces()
        for record in input.records {
            do { try faces.read(record, into: &data, reusing: known) }
            catch { log("press.face unreadable row=%@", record.id) }
        }
        decoded.withLock { $0 = faces }
        let phoneOnly = isPhoneOnly(all)
        var pressed = TranscriptPressInput(
            session: input.sessionKey, presentation: "phone", groups: TranscriptGrouping.groups(rows),
            cards: data.cardSlots, faceEpoch: phoneOnly ? "phone" : "", face: { $0.presented(phoneOnly: phoneOnly) },
            door: TranscriptDoor(leading: (input.opening?.blocks ?? []) + older, after: after,
                                 live: input.liveMessageID.map { .init(rowID: $0.uuidString, waiting: input.waitingLine) }),
            liveID: input.liveMessageID?.uuidString,
            liveText: input.liveMessageID.flatMap { messages[$0.uuidString]?.text },
            openingParagraphs: openingParagraphs,
            hasEarlierMessages: start > 0,
            pageRows: rowLimit
        )
        for row in rows where row.role == "assistant" {
            if let ask = row.face?.answers, !ask.line.isEmpty { pressed.door.said[row.id] = .init(answers: ask) }
        }
        pressed.readMarks = messages.compactMapValues { message in
            guard !message.isStreaming else { return nil }
            let saved = message.matter == nil ? message.savedID : nil
            return TranscriptReadMark(savedID: saved, complete: message.isWhole)
        }
        let live = input.liveMessageID.flatMap { id in rows.last { $0.id == id.uuidString } }
        let tailRow = live.flatMap { row in
            pressed.face(row).seat == .left ? row.id : nil
        }
        return Prepared(input: pressed, attachments: data,
                        lastAssistantID: input.messages.last { $0.role == .assistant }?.id.uuidString,
                        held: held, heldRows: rows.count, tailRow: tailRow, stands: came.stands)
    }

    static func keep(_ image: UIImage, at place: TranscriptAttachmentData.Place, from base64: String?) {
        decodedPictures.withLock { $0[place] = Picture(base64: base64, image: image, isDecoded: true) }
    }

    static func windowStart(_ rows: [MobileTranscriptRow], input: MobileTranscriptInput, rowLimit: Int, held: Set<String>,
                            asked: [String: String], outstanding: Set<String>) -> Int {
        if input.hasNewer { return 0 }
        var acts = Set(input.ownStates.keys.map(\.uuidString))
        acts.formUnion(input.expired.map(\.uuidString))
        acts.formUnion(input.retries.map(\.uuidString))
        if let since = input.since {
            acts.insert(since.message)
            if let first = since.first { acts.insert(first) }
        }
        acts.formUnion(asked.filter { outstanding.contains($0.value) }.keys)
        for message in input.messages {
            if let matter = message.matter, outstanding.contains(matter) { acts.insert(message.id.uuidString) }
        }
        let latest = TranscriptGrouping.windowStart(rows, limit: rowLimit, anchors: [input.liveMessageID?.uuidString])
        let kept = rows[..<latest].firstIndex { held.contains($0.id) || acts.contains($0.id) } ?? latest
        return TranscriptGrouping.runStart(rows, at: kept)
    }

    static func questions(_ records: [ChatMessageRecord]) -> [String: String] {
        var asked: [String: String] = [:]
        for record in records where record.face?.asks == true {
            if let matter = record.askedMatter { asked[MobileTranscriptRow.key(record.id)] = matter }
        }
        return asked
    }

    static func isPhoneOnly(_ rows: [MobileTranscriptRow]) -> Bool {
        rows.allSatisfy { row in
            row.role != "user" || row.isLocal || (row.face?.seat == .right && row.face?.tag == phoneTag)
        }
    }

    static let stateSuffix = "@state", troubleSuffix = "@state-trouble"

    static func stateBlock(id: String, state: OwnMessageState) -> TranscriptBlock {
        var runs = [TranscriptRun(text: state.line)]
        if case .waiting(let wait, _) = state, let update = wait.update {
            runs.append(TranscriptRun(text: " " + MacWait.updateTitle, bold: true, link: update))
        }
        return TranscriptBlock(id: id + (state.isTrouble ? troubleSuffix : stateSuffix), messageID: id, role: "system",
                               kind: .reply(runs: runs, ink: .quiet), source: state.line, lead: .paragraph, foldGroup: nil)
    }

    static func paragraph(_ block: TranscriptBlock, renderer: TranscriptRenderer, day: Date) throws -> TranscriptRenderedParagraph {
        var paragraph = try renderer.prepared(block, relativeTo: day)
        let trouble = block.id.hasSuffix(troubleSuffix)
        guard trouble || block.id.hasSuffix(stateSuffix) else { return paragraph }
        func alignWithMessage(_ text: AttributedString, ink: UIColor?) throws -> AttributedString {
            let ns = NSMutableAttributedString(attributedString: try NSAttributedString(text, including: TranscriptAttributes.self))
            let whole = NSRange(location: 0, length: ns.length)
            ns.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
                let style = NSMutableParagraphStyle()
                if let rendered = value as? NSParagraphStyle { style.setParagraphStyle(rendered) }
                style.alignment = TranscriptDirection.trailing
                ns.addAttribute(.paragraphStyle, value: style, range: range)
            }
            if let ink { ns.addAttribute(.foregroundColor, value: ink, range: whole) }
            return try AttributedString(ns, including: TranscriptAttributes.self)
        }
        paragraph.body = try alignWithMessage(paragraph.body, ink: trouble ? TranscriptInk.trouble : nil)
        paragraph.separator = try alignWithMessage(paragraph.separator, ink: nil)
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
    let press = TranscriptPress<MobileTranscriptRow>()
    let frames = MobileTranscriptFrames()
    private var recent: [String] = []

    private init() {
        Task {
            for await level in MemoryPressureSense.changes where level != .normal {
                recent.removeAll()
                await press.forgetSessions(except: [])
            }
        }
    }

    func opened(_ session: String) {
        recent.removeAll { $0 == session }
        recent.append(session)
        if recent.count > 2 { recent.removeFirst() }
    }

    func close(_ reader: UUID) async {
        await press.remove(reader: reader)
        await press.forgetSessions(except: MemoryPressureSense.isShort ? [] : Set(recent))
    }
}

@MainActor
final class MobileTranscriptFrames: NSObject {
    private var link: CADisplayLink?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func next() async {
        await withCheckedContinuation { waiter in
            waiters.append(waiter)
            if link == nil {
                let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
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
