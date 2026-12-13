import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `ChatClipboardAndAttachmentSupport.swift` | Picker, paste and drop transfers held in the draft while the body validates them; capture and voice acts |

extension FaceAttachment {
    var isPreparing: Bool { bytes == nil && resource == nil }
}

extension NativeAgentShared.ChatAttachmentTypeResolver {
    static let attachmentTypeIdentifiers = ["public.file-url", "public.image"]

    @MainActor
    static func beginDictation(
        _ input: FaceVoiceInput, client: any FaceClient, draft: ChatComposerDraft, isCurrent: () -> Bool,
        prepareDraft: (String, UInt64) -> Void, showToast: (String) -> Void
    ) async -> Bool {
        guard isCurrent() else { return false }
        prepareDraft(draft.text, draft.manualEditRevision)
        showToast("Checking microphone…")
        do {
            guard let started = try await input.start(client: client, session: draft.sessionId) else { return false }
            guard isCurrent() else { input.discardListening(expected: started.operation); return false }
            if started.phase == .listening { showToast("Listening") }
            return started.phase == .listening
        } catch {
            if isCurrent() { showToast(error.localizedDescription) }
            return false
        }
    }

    @MainActor
    static func sendScreenshot(
        _ draft: ComposerSnapshot, client: any FaceClient, canSubmit: () -> Bool,
        submit: @MainActor (String, [FaceAttachment]) async -> AppModel.ChatTurnAcceptance,
        accepted: (String) -> Void, showToast: (String) -> Void
    ) async {
        do {
            let id = UUID()
            let attachment = try admittedAttachment(try await client.act(.captureScreen), id: id.uuidString, warning: showToast)
            guard canSubmit() else { return }
            let prompt = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Look at this screenshot and tell me what you see." : draft.text
            switch await submit(prompt, draft.attachments + [attachment]) {
            case .accepted(let session, _): accepted(session)
            case .rejected(let message): showToast(message)
            }
        } catch { showToast(error.localizedDescription) }
    }

    @MainActor
    static func finishDictation(
        _ input: FaceVoiceInput, draft: ChatComposerDraft, revision: UInt64,
        isCurrent: () -> Bool, base: () -> String, finished: () -> Void,
        attach: (FaceAttachment) -> Void, showToast: (String) -> Void
    ) async -> Bool {
        do {
            let result = try await input.finish()
            guard isCurrent() else { return false }
            defer { finished() }
            guard draft.manualEditRevision == revision else { return true }
            guard result.phase == .finished, let final = result.text,
                  ChatTranscriptPresentation.hasVisibleText(final) else {
                draft.edit(base())
                showToast(result.phase == .cancelled ? "Dictation cancelled" : "No speech detected")
                return result.phase != .cancelled
            }
            draft.edit(ChatAttachmentTypeResolver.voiceDraft(base: base(), transcript: final))
            if let attachment = result.attachment { attach(attachment) }
            return true
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? WireFailure)?.code == "face_act_cancelled" { return false }
            if isCurrent() { finished() }
            showToast(error.localizedDescription)
            return false
        }
    }

    static func admittedAttachment(_ reply: FaceActReply, id: String, warning: (String) -> Void) throws -> FaceAttachment {
        switch reply {
        case .artifact(let artifact):
            guard artifact.bytes != nil || artifact.resource != nil else {
                throw WireFailure(code: "attachment_missing", message: "The attachment reply has no bytes or resource.", cause: nil, effects: .unknown)
            }
            if !artifact.warnings.isEmpty { warning(artifact.warnings.joined(separator: "\n")) }
            return FaceAttachment(id: id, name: artifact.name, mimeType: artifact.mimeType,
                                  byteCount: artifact.bytes?.count ?? 0, resource: artifact.resource, bytes: artifact.bytes)
        case .refused(let failure), .failed(let failure): throw failure
        default:
            throw WireFailure(code: "attachment_reply_mismatch", message: "I did not return a validated attachment.", cause: nil, effects: .unknown)
        }
    }

    @MainActor
    static func ingest(
        _ attachment: FaceAttachment, appModel: AppModel, showWarning: (String) -> Void
    ) async throws -> FaceAttachment {
        let reply = try await appModel.chatAct(.ingestAttachment(AttachmentTransfer(attachment: attachment)))
        return try admittedAttachment(reply, id: attachment.id, warning: showWarning)
    }

    @MainActor
    static func pickFileToAttach(
        attachFile: @escaping @MainActor (URL) -> Void,
        showToast: @escaping @MainActor (String) -> Void,
        emptySelectionMessage: String? = nil
    ) {
        Task {
            guard let urls = await pickAttachmentFiles() else { return }
            if urls.isEmpty, let emptySelectionMessage { showToast(emptySelectionMessage) }
            for url in urls { attachFile(url) }
        }
    }

    static func imageType(in identifiers: [String]) -> String? {
        identifiers.first { imageMIME($0) != nil }
    }

    nonisolated static func loadProviderData(
        _ provider: NSItemProvider, type: String, completion: @escaping @Sendable (Data?, String?) -> Void
    ) {
        provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in completion(data, error?.localizedDescription) }
    }

    static func imageMIME(_ identifier: String) -> String? {
        switch identifier {
        case "public.png": "image/png"
        case "public.jpeg": "image/jpeg"
        case "public.tiff": "image/tiff"
        case "public.heic": "image/heic"
        case "com.compuserve.gif": "image/gif"
        case "org.webmproject.webp": "image/webp"
        default: nil
        }
    }

    @MainActor
    static func clipboardAttachmentProviders() -> [NSItemProvider] {
        (NSPasteboard.general.pasteboardItems ?? []).compactMap { item in
            if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
                return NSItemProvider(item: url as NSURL, typeIdentifier: "public.file-url")
            }
            guard let type = imageType(in: item.types.map(\.rawValue)), let data = item.data(forType: .init(type)) else { return nil }
            return NSItemProvider(item: data as NSData, typeIdentifier: type)
        }
    }

    @MainActor
    static func attachProviders(
        _ providers: [NSItemProvider], appModel: AppModel, sessionId: String, showToast: @escaping @MainActor (String) -> Void
    ) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                let held = appModel.holdChatAttachment(name: provider.suggestedName ?? "Attached file",
                                                       mimeType: "application/octet-stream", in: sessionId)
                loadProviderData(provider, type: "public.file-url") { data, failure in
                    let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    Task { @MainActor in
                        guard failure == nil, let url, url.isFileURL else {
                            appModel.failChatAttachment(held, because: failure ?? "Couldn't read the attached file")
                            return
                        }
                        prepareLocalFile(url, held: held, appModel: appModel, showToast: showToast)
                    }
                }
            } else if let type = imageType(in: provider.registeredTypeIdentifiers), let mime = imageMIME(type) {
                let held = appModel.holdChatAttachment(name: "Attached image", mimeType: mime, in: sessionId)
                loadProviderData(provider, type: type) { data, failure in
                    Task { @MainActor in
                        do {
                            guard failure == nil, let data else {
                                throw WireFailure(code: "attachment_unreadable", message: failure ?? "Couldn't read the attached image",
                                                  cause: nil, effects: .none)
                            }
                            let attachment = FaceAttachment(id: held, name: "Attached image", mimeType: mime,
                                                            byteCount: data.count, resource: nil, bytes: data)
                            let ready = try await ingest(attachment, appModel: appModel, showWarning: showToast)
                            appModel.settleChatAttachment(held, as: ready)
                        } catch {
                            appModel.failChatAttachment(held, because: error.localizedDescription)
                        }
                    }
                }
            } else { showToast("Attach an image or a supported file") }
        }
    }

    @MainActor
    static func pickAttachmentFiles() async -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .pdf, .plainText, .text, .data]
        panel.prompt = "Attach"; panel.message = "Choose an image or document to attach to your chat."
        return (try? await FaceNativePanel.choose(panel)) == .OK ? panel.urls : nil
    }

    @MainActor
    static func attachLocalFile(
        _ url: URL, to appModel: AppModel, sessionId: String, showToast: @escaping @MainActor (String) -> Void
    ) {
        guard let kind = typeAndMime(forExtension: url.pathExtension) else { showToast("Unsupported file type"); return }
        let held = appModel.holdChatAttachment(name: url.lastPathComponent, mimeType: kind.mime, in: sessionId)
        prepareLocalFile(url, held: held, appModel: appModel, showToast: showToast)
    }

    @MainActor
    private static func prepareLocalFile(
        _ url: URL, held: String, appModel: AppModel, showToast: @escaping @MainActor (String) -> Void
    ) {
        Task {
            do {
                guard let kind = typeAndMime(forExtension: url.pathExtension) else {
                    throw WireFailure(code: "attachment_unsupported", message: "Unsupported file type", cause: nil, effects: .none)
                }
                let (grant, size) = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    return (ResourceGrant(id: UUID(), name: url.lastPathComponent,
                                          bookmark: try url.bookmarkData(), writable: false), size)
                }.value
                let attachment = FaceAttachment(id: held, name: grant.name, mimeType: kind.mime,
                                                byteCount: size, resource: grant, bytes: nil)
                let ready = try await ingest(attachment, appModel: appModel, showWarning: showToast)
                if appModel.settleChatAttachment(held, as: ready) {
                    showToast("Attached " + grant.name)
                }
            } catch {
                appModel.failChatAttachment(held, because: error.localizedDescription)
            }
        }
    }
}
