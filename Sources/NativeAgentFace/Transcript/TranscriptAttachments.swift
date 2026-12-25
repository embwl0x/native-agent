import AppKit
import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptAttachments.swift` | The Mac's hosted attachment views on the Shared hosts: the things of the rows held, a step's things and the row some words stand for read from the body when they are first on screen and again when they are opened or changed, the settings a turn changed, box with its voice note's playback and whether it is in sight, host and model, a sent message's chips until the conversation carries them, the look a table was left in (`TableLook`), and the way a thing drawn by one is asked about (`AskAbout`), on the face that holds it when it is a mark |

@MainActor final class TranscriptAttachments: TranscriptAttachmentHosts<TranscriptAttachmentBox, TranscriptAttachmentRoot> {
    var retryMessage: (String) -> Void = { _ in }
    var resolveSent: (String, SentMessageAct) -> Void = { _, _ in }
    var askAbout: (InHand, String, FaceAttention?) -> Void = { _, _, _ in }
    var look: (String) -> TableLook = { _ in TableLook() }
    var takesAsks = false
    var tellReader: (String) -> Void = { _ in }
    var find: () -> TranscriptFind? = { nil }
    var foundLanded: (String, FindMarks.Landing, CGRect) -> Void = { _, _, _ in }
    var rowLanded: (String, Int, CGRect) -> Void = { _, _, _ in }
    var isAway: (ViewDrawing) -> Bool = { _ in false }
    var takeBack: (TranscriptChange) -> Void = { _ in }
    var readStep: @MainActor (String) async throws -> [FaceResolvedAttachment] = { _ in [] }
    var readOpen: @MainActor (String) async throws -> [FaceResolvedAttachment] = { _ in [] }

    private var data: TranscriptAttachmentData?
    private var environment: EnvironmentValues?
    private var hostTraits: TranscriptAttachmentBox.Traits?

    func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        if let height = Self.readHeight(ref), let asleep = sleeping(blockID: blockID, ref: ref, role: role, height: height) { return asleep }
        return hosted(blockID: blockID, ref: ref, role: role)
    }

    override func wake(blockID: String, ref: TranscriptAttachmentRef, role: String) { _ = hosted(blockID: blockID, ref: ref, role: role) }

    private func hosted(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        retained(blockID: blockID, ref: ref, role: role, rebind: { box in
            if Self.readHeight(ref) != nil { read(ref, into: box) } else { box.model = model(ref, blockID: blockID, role: role) }
        }) { resized in
            let box = TranscriptAttachmentBox(blockID: blockID, model: model(ref, blockID: blockID, role: role), look: look)
            _ = bringCurrent(box)
            box.resized = resized
            box.retry = { [weak self] message in self?.retryMessage(message) }
            box.resolveSent = { [weak self] message, act in self?.resolveSent(message, act) }
            box.takeBack = { [weak self] change in self?.takeBack(change) }
            box.tell = { [weak self] words in self?.tellReader(words) }
            if takesAsks { box.asks = AskAbout { [weak self] held, face in self?.askAbout(held, blockID, face) } }
            box.find = { [weak self] in self?.find() }
            box.foundLanded = FindLanded { [weak self] in self?.foundLanded(blockID, $0, $1) }
            box.turns = { [weak self] in self?.turns(blockID, seeking: $0) }
            box.rowLanded = { [weak self] in self?.rowLanded(blockID, $0, $1) }
            box.isAway = { [weak self] in self?.isAway($0) ?? false }
            let host = NSHostingController(rootView: TranscriptAttachmentRoot(box: box))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.view.clipsToBounds = true
            if Self.readHeight(ref) != nil { read(ref, into: box) }
            return (box, host)
        }
    }

    private func model(_ ref: TranscriptAttachmentRef, blockID: String, role: String) -> TranscriptAttachmentModel {
        if Self.readHeight(ref) != nil { return .reading(ref) }
        return data.map { TranscriptAttachmentModel(ref, blockID: blockID, role: role, in: $0) }
            ?? .waiting("Waiting on attachment data… Close this conversation to stop viewing it.")
    }

    private static func readHeight(_ ref: TranscriptAttachmentRef) -> CGFloat? {
        switch ref {
        case .shown: TranscriptThingRow.tileHeight
        case .open: NativeAgentShellLayout.controlHeight
        default: nil
        }
    }

    private func read(_ ref: TranscriptAttachmentRef, into box: TranscriptAttachmentBox) {
        box.reading?.cancel()
        box.reading = Task { [weak self, weak box] in
            guard let readStep = self?.readStep, let readOpen = self?.readOpen else { return }
            let model: TranscriptAttachmentModel
            do {
                switch ref {
                case .shown(let message, _): model = .things(ref.chosen(among: try await readStep(message)).filter { !$0.isGone }, tiles: true)
                case .open(_, let id):
                    guard let thing = try await readOpen(id).first else { return }
                    model = .resolved(thing, ref: ref, role: "assistant", retries: false)
                default: return
                }
            } catch { model = .unavailable(error.localizedDescription) }
            guard !Task.isCancelled, let box, box.model != model else { return }
            box.model = model
            box.resized()
        }
    }

    func readAgain(_ blockID: String) {
        if let ref = self.ref(blockID), Self.readHeight(ref) != nil, let box = self.box(blockID) { read(ref, into: box) }
    }

    override func released(_ box: TranscriptAttachmentBox) {
        box.playback.stop()
        box.reading?.cancel()
    }

    override func sighted(_ box: TranscriptAttachmentBox, _ inSight: Bool) {
        if box.inSight != inSight { box.inSight = inSight }
    }

    override func easesGrowth(of box: TranscriptAttachmentBox) -> Bool {
        switch box.model {
        case .resolved(_, .view, _, _), .resolved(_, .open, _, _), .settings: true
        default: false
        }
    }

    func updateEnvironment(_ environment: EnvironmentValues) {
        let nextTraits = TranscriptAttachmentBox.Traits(environment)
        self.environment = environment
        guard hostTraits != nextTraits else { return }
        hostTraits = nextTraits
        for entry in visibleEntries { _ = bringCurrent(entry.box) }
    }

    override func bringCurrent(_ box: TranscriptAttachmentBox) -> Bool {
        guard let environment, box.traits != hostTraits else { return false }
        box.traits = hostTraits
        box.environment = environment
        return true
    }

    func update(_ data: TranscriptAttachmentData, environment: EnvironmentValues, columnWidth: CGFloat, only blocks: Set<String>? = nil) {
        self.data = data
        self.environment = environment
        if hostTraits == nil { hostTraits = TranscriptAttachmentBox.Traits(environment) }
        refresh(columnWidth: columnWidth, only: blocks) { entry, blockID in
            let dressed = entry.box.environment == nil && bringCurrent(entry.box)
            if entry.box.model.matchesSelfContained(entry.ref) { return dressed }
            let model = TranscriptAttachmentModel(entry.ref, blockID: blockID, role: entry.role, in: data)
            guard model != entry.box.model else { return dressed }
            entry.box.model = model
            return true
        }
    }
}

struct TranscriptAttachmentData: Equatable {
    var sessionID: String
    var things: [String: FaceResolvedAttachment] = [:]
    var retries: Set<String> = []
    var issue: String?
    var sent: [String: FaceAttachment] = [:]
    var held: [String: SentMessageHold] = [:]

    init(sessionID: String) { self.sessionID = sessionID }

    private var shared: Set<String> = []
    private(set) var transient: Set<String> = []

    @MainActor init(_ held: HeldConversation) {
        self = held.indexed
        issue = held.issue
        let unfinished = held.unfinished
        add(unfinished)
        transient = Self.keys(unfinished)
        if let live = held.live {
            for thing in live.things { things[thing.id] = nil }
            add([live])
            transient.formUnion(Self.keys([live]))
        }
    }

    func changes(since old: Self, saved: Set<String>?) -> Set<String> {
        let transient = self.transient.union(old.transient)
        if let saved {
            let liveChanged = transient.contains { things[$0] != old.things[$0] }
            return liveChanged || retries != old.retries ? saved.union(transient) : saved
        }
        var messages = retries.symmetricDifference(old.retries)
        for id in Set(things.keys).union(old.things.keys) where things[id] != old.things[id] {
            if let row = things[id]?.message { messages.insert(row) }
            if let row = old.things[id]?.message { messages.insert(row) }
        }
        var blocks: Set<String> = []
        for index in [things, old.things] {
            for thing in index.values where messages.contains(thing.message) { blocks.insert(thing.id) }
        }
        return blocks
    }

    private static func keys(_ rows: [HeldRow]) -> Set<String> {
        var ids = Set(rows.flatMap { $0.things.map(\.id) })
        if rows.contains(where: { $0.record.face?.trouble != nil }) { ids.insert(TranscriptBlockID.trouble) }
        return ids
    }

    mutating func replace(_ removed: [HeldRow], with added: [HeldRow], among rows: [HeldRow]) -> Set<String> {
        let ids = Self.keys(removed).union(Self.keys(added))
        guard !ids.isEmpty else { return [] }
        for row in removed {
            retries.remove(row.id)
            for thing in row.things { things[thing.id] = nil }
            if row.record.face?.trouble != nil { things[TranscriptBlockID.trouble] = nil }
        }
        add(added)
        let repeated = ids.intersection(shared)
        if !repeated.isEmpty {
            shared.subtract(repeated)
            for id in repeated { things[id] = nil }
            for row in rows {
                for thing in row.things where repeated.contains(thing.id) { include(thing) }
            }
        }
        return ids
    }

    private mutating func include(_ thing: FaceResolvedAttachment) {
        if things[thing.id] == nil { things[thing.id] = thing } else { shared.insert(thing.id) }
    }

    mutating func add(_ rows: [HeldRow]) {
        for row in rows {
            for thing in row.things { include(thing) }
            guard let trouble = row.record.face?.trouble else { continue }
            things[TranscriptBlockID.trouble] = FaceResolvedAttachment(id: TranscriptBlockID.trouble, message: row.id, kind: "trouble", title: "Reply failed",
                                                                       text: trouble.words, resource: nil, card: nil, failure: nil)
            if trouble.retries { retries.insert(row.id) }
        }
    }
}

@MainActor
final class AskAbout {
    private let ask: @MainActor (InHand, FaceAttention?) -> Void
    init(_ ask: @escaping @MainActor (InHand, FaceAttention?) -> Void) { self.ask = ask }
    func callAsFunction(_ thing: InHand, on face: FaceAttention? = nil) { ask(thing, face) }
}

extension EnvironmentValues {
    @Entry var asksAbout: AskAbout? = nil
}

@MainActor @Observable
final class TranscriptAttachmentBox {
    struct Traits: Equatable {
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?
        let quietCaptureSession: ObjectIdentifier?
        let quietOffscreenRead: Bool
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let controlActiveState: ControlActiveState
        let isEnabled: Bool
        let hud: Bool

        init(_ environment: EnvironmentValues) {
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
            quietCaptureSession = environment.quietCaptureSession.map(ObjectIdentifier.init)
            quietOffscreenRead = environment.quietOffscreenRead
            reduceMotion = environment.accessibilityReduceMotion
            reduceTransparency = environment.accessibilityReduceTransparency
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            controlActiveState = environment.controlActiveState
            isEnabled = environment.isEnabled
            hud = environment.hudInk
        }
    }

    var model: TranscriptAttachmentModel { didSet { marked = nil } }
    var environment: EnvironmentValues?
    var inSight = false
    var sought: Int?
    @ObservationIgnored var traits: Traits?
    @ObservationIgnored private(set) lazy var playback = VoiceNotePlayback()
    @ObservationIgnored private(set) lazy var look = given(blockID)
    private let given: (String) -> TableLook
    @ObservationIgnored var reading: Task<Void, Never>?
    @ObservationIgnored var resized: () -> Void = {}
    @ObservationIgnored var retry: (String) -> Void = { _ in }
    @ObservationIgnored var resolveSent: (String, SentMessageAct) -> Void = { _, _ in }
    @ObservationIgnored var takeBack: (TranscriptChange) -> Void = { _ in }
    @ObservationIgnored var tell: (String) -> Void = { _ in }
    @ObservationIgnored var turns: (Bool) -> Void = { _ in }
    @ObservationIgnored var asks: AskAbout?
    @ObservationIgnored var find: () -> TranscriptFind? = { nil }
    @ObservationIgnored var foundLanded = FindLanded { _, _ in }
    @ObservationIgnored var rowLanded: (Int, CGRect) -> Void = { _, _ in }
    @ObservationIgnored var isAway: (ViewDrawing) -> Bool = { _ in false }
    @ObservationIgnored private var marked: (words: FindWords, away: Bool, marks: FindMarks?)?
    let blockID: String

    init(blockID: String, model: TranscriptAttachmentModel, look: @escaping (String) -> TableLook) {
        self.blockID = blockID
        given = look
        self.model = model
    }

    var findMarks: FindMarks? {
        guard let find = find(), find.isOpen, let words = find.found else { return nil }
        let away = self.away
        if marked?.words != words || marked?.away != away {
            marked = (words, away, model.findText(away: away).flatMap { FindMarks($0, words: words) })
        }
        return marked?.marks?.standing(at: find.spot.flatMap { $0.block == blockID ? $0.ordinal : nil })
    }

    var findText: TranscriptFindText? { model.findText(away: away) }

    private var away: Bool {
        if case .resolved(let attachment, _, _, _) = model, let view = attachment.view { isAway(view) } else { false }
    }
}

enum TranscriptAttachmentModel: Equatable {
    case resolved(FaceResolvedAttachment, ref: TranscriptAttachmentRef, role: String, retries: Bool)
    case table(ChatMarkdownTable, TranscriptTableContents)
    case things([FaceResolvedAttachment], tiles: Bool)
    case settings([TranscriptChange])
    case sent([FaceAttachment])
    case held(SentMessageHold, message: String)
    case reading(TranscriptAttachmentRef)
    case waiting(String)
    case unavailable(String)

    init(_ ref: TranscriptAttachmentRef, blockID: String, role: String, in data: TranscriptAttachmentData) {
        switch ref {
        case .table(let table):
            self = .table(table, TranscriptTableContents(table))
        case .images(let messageID, let indices):
            let ids = indices.map { TranscriptAttachmentKind.image.blockID(messageID: messageID, index: $0) }
            let found = ids.compactMap { data.things[$0] }
            let sent = ids.compactMap { data.sent[$0] }
            if found.count == ids.count { self = .things(found.filter { !$0.isGone }, tiles: false) }
            else { self = sent.isEmpty ? .pending(data.issue) : .sent(sent) }
        case .shown, .open: self = .reading(ref)
        case .settings(let changes): self = .settings(changes)
        default:
            if let attachment = data.things[blockID] {
                self = .resolved(attachment, ref: ref, role: role, retries: data.retries.contains(attachment.message))
            } else if let sent = data.sent[blockID] { self = .sent([sent]) }
            else if let hold = data.held[blockID] { self = .held(hold, message: String(blockID.prefix { $0 != "@" })) }
            else { self = .pending(data.issue) }
        }
    }

    private static func pending(_ issue: String?) -> Self { issue.map { .unavailable($0) } ?? .waiting("Loading this attachment…") }

    func findText(away: Bool) -> TranscriptFindText? {
        switch self {
        case .resolved(let attachment, let ref, _, _): TranscriptFindText(ref, resolved: attachment, away: away)
        case .table(_, let contents): TranscriptFindText(cells: contents.plainHeader + contents.plainRows.flatMap(\.self))
        case .things(let things, _): TranscriptFindText(things: things)
        case .settings(let changes): TranscriptFindText(.settings(changes), resolved: nil)
        case .sent, .held, .reading, .waiting, .unavailable: nil
        }
    }

    var isVacant: Bool {
        if case .things(let things, _) = self { things.isEmpty } else { false }
    }

    func matchesSelfContained(_ ref: TranscriptAttachmentRef) -> Bool {
        switch (self, ref) {
        case (.table(let current, _), .table(let next)): current == next
        case (.settings(let current), .settings(let next)): current == next
        case (_, .shown), (_, .open): true
        default: false
        }
    }
}
