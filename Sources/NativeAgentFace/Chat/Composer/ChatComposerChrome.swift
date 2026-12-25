import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatComposerChrome.swift` | `ChatComposerTray`: the attachments a place's draft holds, on one row however many, drawn inside the composer's own box by `ComposerHand`; empty rooms that lead to a connection or a first message |

struct AttachmentChip: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    var attachment: FaceAttachment
    var failure: String? = nil
    var onRemove: () -> Void

    private var folder: Bool { attachment.mimeType == ChatAttachmentTypeResolver.folderMIME }

    private var detail: String {
        if folder {
            guard let count = attachment.local?.items else { return "Folder on this Mac" }
            return "\(count) \(count == 1 ? "item" : "items") on this Mac"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
    }

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            if let bytes = attachment.local?.png, let image = NSImage(data: bytes) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 24, height: 24)
            } else {
                Image(systemName: folder ? "folder" : attachment.mimeType.hasPrefix("image/") ? "photo" : "doc")
                    .font(ShellType.caption)
            }
            Text(attachment.name)
                .font(ShellType.caption)
                .lineLimit(1)
            if let failure {
                Text(failure)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.trouble)
                    .lineLimit(1)
            } else if attachment.isPreparing {
                Text("Preparing…")
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
            } else {
                Text(detail)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
            }
            ShellCloseGlyph(label: "Remove attachment " + attachment.name) { onRemove() }
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .background(solid ? NativeAgentShell.softFill : Color.clear, in: Capsule())
        .glassEffect(solid ? .identity : HouseGlass.plate, in: Capsule())
    }
}

struct ChatProviderConnectEmptyState: View {
    static let title = "Sign in with one account"
    static let detail = "Send your question now. I’ll keep it here and answer when Chat is ready. For a key or help connecting, open Providers."
    static let actionTitle = "Open Providers"

    let needsConnection: Bool
    var onConnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
            if needsConnection {
                NativeEmptyState(title: Self.title, detail: Self.detail, inset: 0)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AccountSignInList(offered: needsConnection)
            if needsConnection {
                Button(Self.actionTitle, action: onConnect)
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .accessibilityIdentifier("chat.empty-state.connect-provider")
            }
        }
        .modifier(FaceObservation(demand: needsConnection ? .key(.settings) : nil))
    }
}

enum ChatSessionListEmptyStatePresentation {
    static func message(totalSessionCount: Int, searchQuery: String) -> String {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if totalSessionCount == 0 && query.isEmpty {
            return "No conversations yet"
        }
        return "No matching conversations"
    }
}

#if DEBUG
func composerCardRequestedForCapture() -> ChatComposerCard? {
    switch ProcessInfo.processInfo.environment["COMPOSER_CARD_OPEN"] {
    case "context": .context
    case "model": .model
    case "effort": .effort
    case "trust": .trust
    default: nil
    }
}
#endif

struct ChatComposerTray: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let session: String

    static let gap: CGFloat = 6
    static let radius = ShellRadius.plate

    var body: some View {
        let attachments = appModel.chatPendingAttachments[session] ?? []
        VStack(spacing: 0) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        ForEach(attachments, id: \.id) { attachment in
                            AttachmentChip(attachment: attachment, failure: appModel.chatAttachmentFailures[attachment.id]) {
                                appModel.discardAttachment(attachment.id, in: session)
                            }
                            .transition(.opacity)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottomLeading))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.glide, reduceMotion: reduceMotion), value: attachments.map(\.id))
    }
}
