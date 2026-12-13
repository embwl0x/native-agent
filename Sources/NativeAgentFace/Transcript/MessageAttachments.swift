import Foundation
import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `MessageAttachments.swift` | Granted transcript resources: image previews, file chips and off-main bookmark resolution |

enum TranscriptResource {
    @concurrent nonisolated static func url(_ resource: ResourceGrant) async throws -> URL {
        try checkedURL(resource)
    }

    nonisolated static func checkedURL(_ resource: ResourceGrant) throws -> URL {
        do { return try resource.resolveURL() }
        catch ResourceGrant.ResolutionError.stale {
            throw WireFailure(code: "stale_attachment_grant", message: "The attachment's resource grant is stale.",
                              cause: "Ask the body for a fresh attachment reading.", effects: .none)
        }
    }

    @concurrent nonisolated static func bytes(_ resource: ResourceGrant) async throws -> Data {
        let url = try await url(resource)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}

struct MessageAttachmentChipView: View {
    let attachment: FaceResolvedAttachment

    var body: some View {
        Label(attachment.title, systemImage: "doc")
            .font(ShellType.labelMedium).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
            .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
            .opensThing(attachment)
    }
}

struct MessageLocalImageAttachmentView: View {
    let attachment: FaceResolvedAttachment
    @Environment(\.quietCaptureSession) private var capture

    @MainActor private static let decoded = NSCache<NSData, NSImage>()

    @MainActor private static func image(_ png: Data) -> NSImage? {
        let key = png as NSData
        if let image = decoded.object(forKey: key) { return image }
        guard let image = NSImage(data: png) else { return nil }
        decoded.setObject(image, forKey: key, cost: png.count)
        return image
    }

    var body: some View {
        if let image = capture.map({ $0.attachmentImages[attachment.id] }) ?? attachment.preview?.png.flatMap(Self.image) {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(maxWidth: 360, maxHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous)
                        .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.8)
                }
                .opensThing(attachment)
        } else {
            VStack(spacing: NativeAgentSpacing.xs) {
                Image(systemName: "exclamationmark.triangle").font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
                Text("Image unavailable").font(ShellType.labelMedium)
                Text(attachment.title).font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: 160, height: 120)
            .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Image attachment unavailable: " + attachment.title)
        }
    }
}
