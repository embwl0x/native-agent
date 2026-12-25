import Foundation
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NativeAgentShared
// Blueprint: | `ShareViewController.swift` | The share sheet: what is being shared, a note, the conversation it goes to, and Send |

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareComposeModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareComposeView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

@MainActor
@Observable
final class ShareComposeModel {
    enum Stage: Equatable { case composing, going, waiting(String) }

    var name = "NativeAgent"
    var note = ""
    var text = ""
    var attachments: [MultimodalAttachment] = []
    var previews: [String: UIImage] = [:]
    var loading = true
    var error: String?
    var stage = Stage.composing
    private let context: NSExtensionContext?
    private let id = UUID()
    fileprivate let pairingFingerprint = SharedChatInbox.identityDefaults?.string(forKey: SharedChatInbox.identityPairingKey)
    fileprivate let place = SharedChatInbox.openPlace

    init(context: NSExtensionContext?) { self.context = context }

    func load() async {
        defer { loading = false }
        guard pairingFingerprint != nil else {
            error = "This iPhone is not paired with a Mac yet."
            return
        }
        do {
            name = try SharedChatInbox.agentName()
            let items = context?.inputItems as? [NSExtensionItem] ?? []
            let providers = items.flatMap { $0.attachments ?? [] }
            guard !providers.isEmpty, providers.count <= SharedChatInbox.maxItems else {
                throw SharedChatInbox.failure("Share between one and four items at a time.")
            }
            var parts: [String] = []
            var files: [MultimodalAttachment] = []
            var images: [String: UIImage] = [:]
            for provider in providers {
                let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
                if types.contains(where: { $0.conforms(to: .image) && !$0.conforms(to: .svg) }), !types.contains(where: { $0.conforms(to: .pdf) }) {
                    let raw = try await data(from: provider, type: UTType.image.identifier)
                    let jpeg = try await Task.detached(priority: .userInitiated) { try MobileChatAttachmentPreparation.picture(raw) }.value
                    let image = MultimodalAttachment(type: "image", base64: jpeg.base64EncodedString(),
                        mime: "image/jpeg", name: "Shared-\(files.count + 1).jpg", byteSize: jpeg.count)
                    images[image.id] = UIImage(data: jpeg)
                    files.append(image)
                } else if Self.areWords(types), let words = try await sharedText(from: provider, isLink: types.contains { $0.conforms(to: .url) }) {
                    parts.append(words)
                } else {
                    files.append(try await file(from: provider, types))
                }
            }
            let joined = parts.joined(separator: "\n\n")
            guard joined.utf8.count <= SharedChatInbox.maxTextBytes else {
                throw SharedChatInbox.failure("This text is too long to share. Select a shorter passage.")
            }
            text = joined
            attachments = files
            previews = images
        } catch { self.error = error.localizedDescription }
    }

    private static func areWords(_ types: [UTType]) -> Bool {
        let words: Set<UTType> = [.text, .plainText, .utf8PlainText, .utf16PlainText, .rtf, .html]
        return !types.contains { $0.conforms(to: .fileURL) || $0.conforms(to: .pdf) }
            && types.contains { $0.conforms(to: .url) || words.contains($0) }
    }

    private func file(from provider: NSItemProvider, _ types: [UTType]) async throws -> MultimodalAttachment {
        guard let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) else {
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, error in
                    guard let url, url.isFileURL else {
                        return continuation.resume(throwing: error ?? SharedChatInbox.failure("The shared file is unavailable."))
                    }
                    let isOpen = url.startAccessingSecurityScopedResource()
                    defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
                    continuation.resume(with: Result { try MobileChatAttachmentPreparation.fileAttachment(from: url) })
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                if let error { continuation.resume(throwing: error) }
                else if let url { continuation.resume(with: Result { try MobileChatAttachmentPreparation.fileAttachment(from: url) }) }
                else { continuation.resume(throwing: SharedChatInbox.failure("The shared file is unavailable.")) }
            }
        }
    }

    private func data(from provider: NSItemProvider, type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                if let error { continuation.resume(throwing: error) }
                else if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: SharedChatInbox.failure("The shared file is unavailable.")) }
            }
        }
    }

    private func sharedText(from provider: NSItemProvider, isLink: Bool) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: (isLink ? UTType.url : UTType.text).identifier, options: nil) { item, error in
                if let error { continuation.resume(throwing: error) }
                else if let url = item as? URL { continuation.resume(returning: url.isFileURL ? nil : url.absoluteString) }
                else if let text = item as? String { continuation.resume(returning: text) }
                else if let text = item as? NSAttributedString { continuation.resume(returning: text.string) }
                else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: text)
                } else { continuation.resume(throwing: SharedChatInbox.failure("The shared text is unavailable.")) }
            }
        }
    }

    func send() async {
        guard stage == .composing else { return }
        let item: SharedChatItem
        do {
            let isDocument = text.count > InHand.carryLimit, whole = Data(text.utf8)
            let document = isDocument ? [MultimodalAttachment(type: "file", base64: whole.base64EncodedString(), mime: "text/plain",
                                                              name: "Shared text.txt", byteSize: whole.count)] : []
            item = try ShareSending.signed(SharedChatItem(
                id: id, createdAt: Date(), text: note.trimmingCharacters(in: .whitespacesAndNewlines),
                handed: text.isEmpty || isDocument ? nil : text, attachments: attachments + document, pairingFingerprint: pairingFingerprint, place: place))
            try SharedChatInbox.save(item)
            error = nil
        } catch {
            self.error = error.localizedDescription
            return
        }
        guard let message = item.message else {
            stage = .waiting("It's kept on this iPhone and goes by itself the next time I'm awake here.")
            return
        }
        stage = .going
        do {
            try await ShareSending.send(message, pressed: item.createdAt)
            try SharedChatInbox.retireTransferred(SharedChatInbox.file(id))
            finish()
        } catch {
            ModuleLog(category: "NativeAgentShare")("[NativeAgentShare] shared message %@ waits: %@", id.uuidString, error.localizedDescription)
            stage = .waiting("I couldn't reach iCloud just now. It's kept on this iPhone and goes by itself the next time I'm awake here.")
        }
    }

    var placeName: String { place.map { "\u{201C}\($0.title)\u{201D}" } ?? "the conversation open there" }

    func finish() { context?.completeRequest(returningItems: nil) }
}

private struct ShareComposeView: View {
    @Bindable var model: ShareComposeModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentMobileTheme.Spacing.lg) {
                    if case .waiting(let words) = model.stage {
                        Label("Waiting to go to \(model.placeName)", systemImage: "clock")
                            .font(.system(.title2, weight: .semibold))
                        Text(words)
                    } else if model.stage == .going {
                        ProgressView("Sending to \(model.placeName)…")
                    } else if model.loading {
                        ProgressView("Loading shared item…")
                    } else if model.pairingFingerprint != nil {
                        TextField("Add a note (optional)", text: $model.note, axis: .vertical)
                            .lineLimit(3...6).font(.system(.body, weight: .regular)).mobileCard()
                        if !model.text.isEmpty {
                            Text(model.text).font(.system(.body, weight: .regular)).textSelection(.enabled).mobileCard()
                        }
                        ForEach(model.attachments) { item in
                            VStack(alignment: .leading) {
                                if let image = model.previews[item.id] {
                                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                                }
                                Label(item.name ?? "Attachment", systemImage: item.type == "image" ? "photo" : "doc")
                                    .font(.system(.callout, weight: .regular))
                            }.mobileCard()
                        }
                        Text("Goes to \(model.placeName).")
                            .font(.system(.caption, weight: .regular)).foregroundStyle(NativeAgentMobileTheme.Colors.secondary)
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(NativeAgentMobileTheme.Colors.trouble)
                    }
                }.padding(NativeAgentMobileTheme.Spacing.xl)
            }
            .background(NativeAgentMobileTheme.Colors.canvas)
            .navigationTitle("Share to \(model.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.stage == .composing ? "Cancel" : "Done") { model.finish() }
                }
                if model.stage == .composing, model.pairingFingerprint != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") { Task { await model.send() } }
                            .buttonStyle(.glassProminent)
                            .disabled(model.loading || (model.text.isEmpty && model.attachments.isEmpty))
                    }
                }
            }
            .tint(NativeAgentMobileTheme.Colors.accent)
        }
        .task { await model.load() }
    }
}
