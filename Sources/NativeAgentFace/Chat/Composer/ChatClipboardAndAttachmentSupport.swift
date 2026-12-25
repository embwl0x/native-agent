import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatClipboardAndAttachmentSupport.swift` | Picker, paste, drop and handed-over transfers held in the draft while the body validates them |

extension FaceAttachment {
    var isPreparing: Bool { local == nil && bytes == nil && resource == nil }
    var askedBack: String { name + " isn’t attached. Remove it or attach it again to send." }
}

extension NativeAgentShared.ChatAttachmentTypeResolver {
    static let attachmentTypeIdentifiers = ["public.file-url", "public.image"]

    static func admittedAttachment(_ reply: FaceActReply, id: String? = nil, warning: (String) -> Void) throws -> FaceAttachment {
        switch reply {
        case .artifact(let artifact):
            if let local = artifact.local, id == nil || local.id == id, local.local != nil { return local }
            guard let id, let bytes = artifact.bytes else {
                throw WireFailure(code: "attachment_missing", message: "I couldn’t prepare that attachment.", cause: nil, effects: .unknown)
            }
            if !artifact.warnings.isEmpty { warning(artifact.warnings.joined(separator: "\n")) }
            return FaceAttachment(id: id, name: artifact.name, mimeType: artifact.mimeType,
                                  byteCount: bytes.count, resource: nil, bytes: bytes)
        case .refused(let failure), .failed(let failure): throw failure
        default:
            throw WireFailure(code: "attachment_reply_mismatch", message: "I did not return a validated attachment.", cause: nil, effects: .unknown)
        }
    }

    @MainActor
    static func ingest(
        _ attachment: FaceAttachment, appModel: AppModel, sessionId: String
    ) async throws -> FaceAttachment {
        let reply = try await appModel.checkedFaceAct(.ingestAttachment(AttachmentTransfer(attachment: attachment)))
        return try admittedAttachment(reply, id: attachment.id, warning: { appModel.composerDraft(for: sessionId).notes.show($0) })
    }

    @MainActor
    static func pickFileToAttach(
        for appModel: AppModel, sessionId: String
    ) {
        Task {
            for url in await pickAttachmentFiles() ?? [] { attachLocalFile(url, to: appModel, sessionId: sessionId) }
        }
    }

    nonisolated static func loadProviderData(
        _ provider: NSItemProvider, type: String, completion: @escaping @Sendable (Data?, String?) -> Void
    ) {
        provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in completion(data, error?.localizedDescription) }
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
        _ providers: [NSItemProvider], appModel: AppModel, sessionId: String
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
                        prepareLocalFile(url, held: held, appModel: appModel, sessionId: sessionId)
                    }
                }
            } else if let type = imageType(in: provider.registeredTypeIdentifiers), let mime = imageMIME(type) {
                let held = appModel.holdChatAttachment(name: "Attached image", mimeType: mime, in: sessionId)
                loadProviderData(provider, type: type) { data, failure in
                    Task { @MainActor in
                        guard failure == nil, let data else {
                            appModel.failChatAttachment(held, because: failure ?? "Couldn't read the attached image")
                            return
                        }
                        await admit(FaceAttachment(id: held, name: "Attached image", mimeType: mime, byteCount: data.count, resource: nil, bytes: data),
                                    appModel: appModel, sessionId: sessionId)
                    }
                }
            } else { appModel.composerDraft(for: sessionId).notes.show("I can take a file or folder.") }
        }
    }

    @MainActor
    @discardableResult
    static func attachPicture(_ picture: FaceAttachment, to appModel: AppModel, sessionId: String) -> String {
        if picture.local != nil {
            appModel.chatPendingAttachments[sessionId, default: []].append(picture)
            appModel.picture.keepWords(in: sessionId)
            return picture.id
        }
        var held = picture
        held.id = appModel.holdChatAttachment(name: picture.name, mimeType: picture.mimeType, in: sessionId)
        Task { [held] in await admit(held, appModel: appModel, sessionId: sessionId) }
        return held.id
    }

    @MainActor
    private static func admit(_ attachment: FaceAttachment, appModel: AppModel, sessionId: String) async {
        do {
            let ready = try await ingest(attachment, appModel: appModel, sessionId: sessionId)
            appModel.settleChatAttachment(attachment.id, as: ready)
        } catch { appModel.failChatAttachment(attachment.id, because: error.localizedDescription) }
    }

    @MainActor
    static func pickAttachmentFiles() async -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.prompt = "Attach"; panel.message = "Choose files or folders to attach to your chat."
        return (try? await FaceNativePanel.choose(panel)) == .OK ? panel.urls : nil
    }

    @MainActor
    static func attachLocalFile(
        _ url: URL, to appModel: AppModel, sessionId: String
    ) {
        let kind = anyTypeAndMime(forExtension: url.pathExtension)
        let held = appModel.holdChatAttachment(name: url.lastPathComponent, mimeType: kind.mime, in: sessionId)
        prepareLocalFile(url, held: held, appModel: appModel, sessionId: sessionId)
    }

    @MainActor
    private static func prepareLocalFile(
        _ url: URL, held: String, appModel: AppModel, sessionId: String
    ) {
        Task {
            do {
                let kind = anyTypeAndMime(forExtension: url.pathExtension)
                let (grant, size) = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let facts = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                    let size = facts.isDirectory == true ? 0 : facts.fileSize ?? 0
                    return (ResourceGrant(id: UUID(), name: url.lastPathComponent,
                                          bookmark: try url.bookmarkData(), writable: false), size)
                }.value
                let attachment = FaceAttachment(id: held, name: grant.name, mimeType: kind.mime,
                                                byteCount: size, resource: grant, bytes: nil)
                await admit(attachment, appModel: appModel, sessionId: sessionId)
            } catch {
                appModel.failChatAttachment(held, because: error.localizedDescription)
            }
        }
    }
}
