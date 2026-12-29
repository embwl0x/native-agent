import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatComposerDraft.swift` | `ChatComposerDraft`: A place's text, why it cannot go as it stands, what was last said about it, a question offered to an empty field (`offer`), and its one dictation shared by every composer there. The first words replace the selection once character composition ends. Discard or an empty final gives back an untouched selection and its clip ranges. |

struct DraftOffer: Codable, Equatable, Sendable {
    let pictures: [String]
}

@MainActor
@Observable
final class ChatComposerDraft {
    private(set) var text = ""
    private(set) var hasVisibleText = false
    private(set) var sessionId: String
    var editedAt = Date.distantPast
    private(set) var manualEditRevision: UInt64 = 0
    private(set) var issue: String?
    var remark: String?
    private(set) var takeUps = 0
    private(set) var untouchedOffer: DraftOffer?
    @ObservationIgnored private(set) var offered = false
    let notes = ChatToastQueue(displayDuration: 4)
    @ObservationIgnored var wordsChanged: ((ChatComposerDraft) -> Void)?
    @ObservationIgnored weak var editor: ComposerEditor? { didSet { if editor == nil { Task { composed() } } } }
    @ObservationIgnored private var reported: EditedRange?
    @ObservationIgnored private var owesEditor = false
    @ObservationIgnored private var composition: [CheckedContinuation<Void, Never>] = []

    init(sessionId: String) { self.sessionId = sessionId }
    func adopt(session: String) {
        if sessionId != session { endDictation() }
        sessionId = session
    }

    func edit(_ newText: String, typed: Bool = false) {
        guard text != newText else { return }
        if manualEditRevision == .max { manualEditRevision = 0 }
        else { manualEditRevision += 1 }
        if followsWords {
            let change = (typed ? reported : nil).flatMap { $0.turns(text, into: newText) ? $0 : nil }
                ?? EditedRange(range: 0..<text.utf16.count, count: newText.utf16.count)
            dictation?.follow(change)
            for clip in spoken.keys { spoken[clip]?.follow(change) }
        }
        reported = nil
        if issue != nil { issue = nil }
        if remark != nil { remark = nil }
        replaceText(newText, typed: typed)
        editedAt = Date()
    }

    func report(_ change: EditedRange?) { reported = change.map { reported?.then($0) ?? $0 } }

    func takesWrite(of length: Int) -> Bool {
        defer { owesEditor = false }
        return owesEditor && length == text.utf16.count
    }

    func hold(because reason: String) { issue = reason }

    @MainActor private final class Dictation {
        let owner: UUID
        let model: AppModel
        var span: DictatedSpan
        var original: String?
        var originalClips: [String: DictatedSpan] = [:]
        var heard: SpeechUtterance.Hypothesis?
        var latest: SpeechUtterance.Hypothesis?
        var starting = true
        var finishing = false
        var discarded = false
        var submission: (owner: UUID, revision: UInt64, action: @MainActor () -> Void)?

        init(owner: UUID, model: AppModel, span: DictatedSpan) {
            self.owner = owner
            self.model = model
            self.span = span
        }

        func follow(_ change: EditedRange) {
            let before = span.range
            span.follow(change)
            guard let original, !originalClips.isEmpty, !span.hasCorrections else { return }
            let shift = change.range.lowerBound >= before.upperBound ? original.utf16.count - before.count : 0
            let range = (change.range.lowerBound + shift)..<(change.range.upperBound + shift)
            for clip in originalClips.keys { originalClips[clip]?.follow(EditedRange(range: range, count: change.count)) }
        }
    }

    let voiceInput = FaceVoiceInput()
    private var dictation: Dictation? {
        didSet {
            editor?.drawHeard()
            if (oldValue == nil) != (dictation == nil) { wordsChanged?(self) }
        }
    }
    @ObservationIgnored private var spoken: [String: DictatedSpan] = [:]
    var dictating: Bool { dictation != nil }
    var isHeard: Bool { hasVisibleText || dictating }
    var followsWords: Bool { dictation != nil || !spoken.isEmpty }
    var heardRange: Range<Int>? {
        guard let dictation, dictation.heard != nil, !dictation.span.range.isEmpty else { return nil }
        return dictation.span.range
    }

    func ownsDictation(_ owner: UUID) -> Bool { dictation?.owner == owner }

    func withSpokenWords(_ attachments: [FaceAttachment]) -> [FaceAttachment] {
        attachments.map { attachment in
            guard attachment.utterance != nil, let span = spoken[attachment.id] else { return attachment }
            var attachment = attachment
            attachment.utterance?.correctedText = span.words(in: text).trimmingCharacters(in: .whitespacesAndNewlines)
            attachment.utterance?.correctedSegments = span.correctedSegments
            return attachment
        }
    }

    var clips: [String: DictatedSpan] { spoken }

    func releaseSpokenWords(_ clips: Set<String>) {
        for clip in clips {
            spoken[clip] = nil
            dictation?.originalClips[clip] = nil
        }
    }

    func take(_ words: String, clips: [String: DictatedSpan], offer: DraftOffer?, restoring: Bool = false) {
        replaceDraft(words, clips: clips, offer: offer, restoring: restoring)
        takeUps &+= 1
    }

    func offer(_ words: String?, pictures: [String]? = nil) {
        guard !dictating, !hasVisibleText || untouchedOffer != nil else { return }
        replaceDraft(words ?? "", offer: pictures.map { DraftOffer(pictures: $0) })
        offered = words != nil
        if offered { DispatchQueue.main.async { [weak self] in self?.editor?.takeOffer() } }
    }

    private func replaceDraft(_ words: String, clips: [String: DictatedSpan]? = nil, offer: DraftOffer?, restoring: Bool = false) {
        let notify = wordsChanged
        wordsChanged = nil
        edit(words)
        if let clips { spoken = clips }
        untouchedOffer = offer
        offered = offer != nil && hasVisibleText
        wordsChanged = notify
        if !restoring { notify?(self) }
    }

    func takesOffer() -> Bool {
        defer { offered = false }
        return offered
    }

    func receiveDictation(_ value: VoiceFace) {
        guard let dictation, !dictation.discarded, voiceInput.operation == value.operation else { return }
        voiceInput.receive(value)
        if let transcript = value.text, ChatTranscriptPresentation.hasVisibleText(transcript) {
            dictation.latest = .init(text: transcript, segments: value.segments ?? [])
            hearLatest()
        }
        if value.phase == .finished { finish(dictation) }
    }

    private func hearLatest() {
        guard let dictation, !dictation.discarded, let latest = dictation.latest, editor?.isComposing != true else { return }
        dictation.latest = nil
        hear(latest, in: dictation)
    }

    func composed() {
        guard editor?.isComposing != true else { return }
        hearLatest()
        let waiting = composition
        composition = []
        for waiter in waiting { waiter.resume() }
    }

    private func compositionEnds() async {
        while editor?.isComposing == true { await withCheckedContinuation { composition.append($0) } }
    }

    @discardableResult
    private func hear(_ transcript: SpeechUtterance.Hypothesis, in dictation: Dictation) -> Bool {
        guard transcript != dictation.heard else { return true }
        let shown = dictation.span.words(in: text)
        guard let joined = dictation.span.joined(heard: dictation.heard?.text ?? "", shown: shown, now: transcript) else { return false }
        let replacing = dictation.heard == nil && !shown.isEmpty
        if replacing {
            dictation.original = shown
            dictation.originalClips = spoken
        }
        dictation.heard = transcript
        if replacing || joined != shown { place(joined, in: dictation, replacing: replacing) }
        return true
    }

    private func place(_ words: String, in dictation: Dictation, replacing: Bool = false, restoring: Bool = false) {
        let whole = text as NSString
        let span = dictation.span
        let opens = span.range.isEmpty && !words.isEmpty && dictation.original == nil
        let range = words.isEmpty ? span.owned : span.range
        let head = whole.substring(to: range.lowerBound), tail = whole.substring(from: range.upperBound)
        let lead = opens ? TextBoundary.space(head.last, words.first) : ""
        let trail = opens ? TextBoundary.space(words.last, tail.first) : ""
        let placed = lead + words + trail
        let previous = whole.substring(with: NSRange(range))
        let changed = previous != placed
        let kept = changed ? previous.commonPrefix(with: placed, options: .literal).utf16.count : range.count
        let change = EditedRange(range: (range.lowerBound + kept)..<range.upperBound, count: changed ? placed.utf16.count - kept : 0)
        for clip in spoken.keys {
            if restoring, let original = dictation.originalClips[clip] { spoken[clip] = original }
            else if changed { spoken[clip]?.follow(change) }
        }
        if changed {
            dictation.span.stand(at: range.lowerBound + lead.utf16.count, count: words.utf16.count,
                                 lead: !words.isEmpty && (span.lead || !lead.isEmpty), trail: !words.isEmpty && (span.trail || !trail.isEmpty))
        }
        reported = nil
        editor?.keepSelection(through: change, after: dictation.span.range.upperBound,
                              replacing: replacing || restoring ? range : nil, restoring: restoring)
        if changed {
            replaceText(head + placed + tail, typed: false)
        } else {
            editor?.applySelection()
            editor?.drawHeard()
        }
        editedAt = Date()
    }

    private func withdraw(_ dictation: Dictation) {
        guard let heard = dictation.heard, !dictation.span.hasCorrections, dictation.span.words(in: text) == heard.text else { return }
        place(dictation.original ?? "", in: dictation, restoring: dictation.original != nil)
    }

    func endDictation(owner: UUID? = nil, discard: Bool = false) {
        guard let current = dictation, !current.discarded else { return }
        if let owner, current.owner != owner {
            if current.submission?.owner == owner { current.submission = nil }
            return
        }
        if !discard, !current.starting {
            current.submission = nil
            finish(current)
            return
        }
        voiceInput.discardListening(finishing: current.finishing)
        guard discard, editor?.isComposing == true else {
            if discard { withdraw(current) }
            dictation = nil
            return
        }
        current.discarded = true
        Task { @MainActor in
            await compositionEnds()
            guard dictation === current else { return }
            withdraw(current)
            dictation = nil
        }
    }

    func toggleVoice(owner: UUID, model: AppModel) {
        if let current = dictation {
            guard !current.discarded else { return }
            if current.starting { endDictation(discard: true) }
            else { finish(current) }
            return
        }
        editor?.takeOffer()
        let end = text.utf16.count
        let selection = editor?.selection?.clamped(to: 0..<end) ?? (end..<end)
        let current = Dictation(owner: owner, model: model, span: DictatedSpan(replacing: selection))
        dictation = current
        Task { @MainActor in
            guard dictation === current else { return }
            do {
                let started = try await voiceInput.start(client: model.client, session: sessionId)
                guard dictation === current else { return }
                guard started?.phase == .listening else { endDictation(discard: true); return }
                current.starting = false
                if current.submission != nil { finish(current) }
            } catch {
                guard dictation === current else { return }
                dictation = nil
                notes.show(error.localizedDescription)
            }
        }
    }

    func settleDictation(owner: UUID, then action: @escaping @MainActor () -> Void) -> Bool {
        guard let current = dictation, !current.discarded else { return false }
        if current.submission == nil { current.submission = (owner, manualEditRevision, action) }
        if !current.starting { finish(current) }
        return true
    }

    private func finish(_ current: Dictation) {
        guard !current.finishing else { return }
        current.finishing = true
        Task { @MainActor in
            guard dictation === current else { return }
            do {
                let result = try await voiceInput.finish()
                await compositionEnds()
                guard dictation === current, !current.discarded else { return }
                guard current.model.chatComposerDrafts[sessionId] === self else { dictation = nil; return }
                let review = settled(result, in: current)
                let submitted = current.submission
                dictation = nil
                if let review { notes.show(review) }
                else if let submitted {
                    if submitted.revision == manualEditRevision { submitted.action() }
                    else { notes.show("The message changed while your last words settled. Send it when it is ready.") }
                }
            } catch {
                await compositionEnds()
                guard dictation === current, !current.discarded else { return }
                hearLatest()
                dictation = nil
                if !Task.isCancelled, !(error is CancellationError), (error as? WireFailure)?.code != "face_act_cancelled" {
                    notes.show(error.localizedDescription)
                }
            }
        }
    }

    private func settled(_ result: VoiceFace, in current: Dictation) -> String? {
        guard let final = result.text, ChatTranscriptPresentation.hasVisibleText(final) else {
            current.submission = nil
            withdraw(current)
            if result.phase == .cancelled { return "Dictation cancelled" }
            return "I didn't catch that."
        }
        let segments = result.attachment?.utterance?.hypotheses.first?.segments ?? result.segments ?? []
        let agreed = hear(.init(text: final, segments: segments), in: current)
        if let clip = result.attachment {
            current.span.close(agreed: agreed)
            spoken[clip.id] = current.span
            current.model.chatPendingAttachments[sessionId, default: []].append(clip)
        }
        if case .unavailable(let failure) = result.state { return failure.localizedDescription }
        return agreed ? nil : "Your correction was kept. I heard “\(final)”."
    }

    private func replaceText(_ newText: String, typed: Bool) {
        guard text != newText else { return }
        untouchedOffer = nil
        offered = false
        text = newText
        owesEditor = !typed && editor != nil
        let visible = ChatTranscriptPresentation.hasVisibleText(newText)
        if hasVisibleText != visible { hasVisibleText = visible }
        wordsChanged?(self)
    }

    var textBinding: Binding<String> {
        Binding(get: { self.text }, set: {
            self.edit($0, typed: true)
        })
    }
}
