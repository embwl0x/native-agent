import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatComposerDraft.swift` | `ChatComposerDraft`: Session-owned text, edits and one dictation shared by Chat, HUD and detached composers |

@MainActor
@Observable
final class ChatComposerDraft {
    private(set) var text = ""
    private(set) var hasVisibleText = false
    private(set) var sessionId: String
    var editedAt = Date.distantPast
    private(set) var manualEditRevision: UInt64 = 0

    init(sessionId: String) { self.sessionId = sessionId }
    func adopt(session: String) {
        if sessionId != session { endDictation() }
        sessionId = session
    }

    func edit(_ newText: String) {
        guard text != newText else { return }
        if manualEditRevision == .max { manualEditRevision = 0 }
        else { manualEditRevision += 1 }
        replaceText(newText)
        editedAt = Date()
    }

    @MainActor private final class Dictation {
        let owner: UUID
        let base: String
        let revision: UInt64
        var starting = true
        var finishing = false
        var submission: (owner: UUID, revision: UInt64, action: @MainActor () -> Void)?

        init(owner: UUID, base: String, revision: UInt64) {
            self.owner = owner
            self.base = base
            self.revision = revision
        }
    }

    let voiceInput = FaceVoiceInput()
    private var dictation: Dictation?
    var dictating: Bool { dictation != nil }

    func ownsDictation(_ owner: UUID) -> Bool { dictation?.owner == owner }

    func receiveDictation(_ value: VoiceFace) {
        guard let dictation, voiceInput.operation == value.operation else { return }
        voiceInput.receive(value)
        guard manualEditRevision == dictation.revision, let transcript = value.text,
              ChatTranscriptPresentation.hasVisibleText(transcript) else { return }
        let partial = ChatAttachmentTypeResolver.voiceDraft(base: dictation.base, transcript: transcript)
        guard text != partial else { return }
        replaceText(partial)
        editedAt = Date()
    }

    func endDictation(owner: UUID? = nil, discard: Bool = false) {
        guard let current = dictation else { return }
        if let owner, current.owner != owner {
            if current.submission?.owner == owner { current.submission = nil }
            return
        }
        dictation = nil
        if discard, manualEditRevision == current.revision { edit(current.base) }
        voiceInput.discardListening(finishing: current.finishing)
    }

    func toggleVoice(owner: UUID, model: AppModel, toast: @escaping @MainActor (String) -> Void) {
        if let current = dictation {
            if current.starting { endDictation(discard: true) }
            else { finish(current, model: model, toast: toast) }
            return
        }
        let current = Dictation(owner: owner, base: text, revision: manualEditRevision)
        dictation = current
        toast("Checking microphone…")
        Task { @MainActor in
            guard dictation === current else { return }
            do {
                let started = try await voiceInput.start(client: model.client, session: sessionId)
                guard dictation === current else { return }
                guard started?.phase == .listening else { endDictation(); return }
                current.starting = false
                if current.submission != nil { finish(current, model: model, toast: toast) }
                else { toast("Listening") }
            } catch {
                guard dictation === current else { return }
                dictation = nil
                toast(error.localizedDescription)
            }
        }
    }

    func settleDictation(owner: UUID, model: AppModel, toast: @escaping @MainActor (String) -> Void,
                         then action: @escaping @MainActor () -> Void) -> Bool {
        guard let current = dictation else { return false }
        if current.submission == nil { current.submission = (owner, manualEditRevision, action) }
        if !current.starting { finish(current, model: model, toast: toast) }
        return true
    }

    private func finish(_ current: Dictation, model: AppModel, toast: @escaping @MainActor (String) -> Void) {
        guard !current.finishing else { return }
        current.finishing = true
        Task { @MainActor in
            guard dictation === current else { return }
            do {
                let result = try await voiceInput.finish()
                guard dictation === current else { return }
                dictation = nil
                guard model.chatComposerDrafts[sessionId] === self else { return }
                let submitted = current.submission
                let unchanged = submitted?.revision == manualEditRevision
                if manualEditRevision == current.revision {
                    if result.phase == .finished, let final = result.text, ChatTranscriptPresentation.hasVisibleText(final) {
                        edit(ChatAttachmentTypeResolver.voiceDraft(base: current.base, transcript: final))
                        if let attachment = result.attachment { model.chatPendingAttachments[sessionId, default: []].append(attachment) }
                    } else {
                        edit(current.base)
                        toast(result.phase == .cancelled ? "Dictation cancelled" : "No speech detected")
                    }
                }
                if unchanged, result.phase == .finished { submitted?.action() }
            } catch {
                guard dictation === current else { return }
                dictation = nil
                if !Task.isCancelled, !(error is CancellationError), (error as? WireFailure)?.code != "face_act_cancelled" {
                    toast(error.localizedDescription)
                }
            }
        }
    }

    private func replaceText(_ newText: String) {
        guard text != newText else { return }
        text = newText
        let visible = ChatTranscriptPresentation.hasVisibleText(newText)
        if hasVisibleText != visible { hasVisibleText = visible }
    }

    var textBinding: Binding<String> {
        Binding(get: { self.text }, set: {
            let typed = $0 != self.text
            self.edit($0)
            if typed { FaceFollows.shared.personTyped() }
        })
    }
}
