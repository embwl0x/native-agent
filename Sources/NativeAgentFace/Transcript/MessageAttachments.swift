import Foundation
import SwiftUI
import AppKit
import ImageIO
import NativeAgentShared

// Blueprint: | `MessageAttachments.swift` | Granted transcript resources: image previews, file chips, off-main bookmark resolution, and image bytes decoded off main once and held by their bytes |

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

@MainActor
enum DecodedImages {
    private static let images = NSCache<NSData, NSImage>()
    private static var decoding: [Data: Task<Void, Never>] = [:]

    static func held(_ data: Data) -> NSImage? { images.object(forKey: data as NSData) }

    static func image(_ data: Data) async -> NSImage? {
        if let image = held(data) { return image }
        let work = decoding[data] ?? Task {
            if let image = await decode(data) { images.setObject(image, forKey: data as NSData, cost: data.count) }
            decoding[data] = nil
        }
        decoding[data] = work
        await work.value
        return held(data)
    }

    @concurrent nonisolated private static func decode(_ data: Data) async -> sending NSImage? {
        let options = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

struct MessageAttachmentChipView: View {
    let attachment: FaceResolvedAttachment

    var body: some View {
        Label(attachment.title, systemImage: "doc")
            .font(ShellType.labelMedium).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
            .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
            .plateWords()
            .opensThing(attachment)
    }
}

struct MessageLocalImageAttachmentView: View {
    let attachment: FaceResolvedAttachment
    @Environment(\.quietCaptureSession) private var capture
    @State private var decoded: (png: Data, image: NSImage?)?

    var body: some View {
        let png = capture == nil ? attachment.preview?.png : nil
        let held = png.flatMap { DecodedImages.held($0) }
        let own = held == nil ? png.flatMap { png in decoded.flatMap { $0.png == png ? $0 : nil } } : nil
        Group {
            if let image = capture.map({ $0.attachmentImages[attachment.id] }) ?? held ?? own?.image {
                shown(image)
            } else if png != nil, own == nil {
                Color.clear
                    .frame(width: 160, height: 120)
                    .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
                    .accessibilityLabel("Reading the image: " + attachment.title)
            } else {
                unavailable
            }
        }
        .task(id: png) {
            guard let png, DecodedImages.held(png) == nil else { return }
            let image = await DecodedImages.image(png)
            guard !Task.isCancelled else { return }
            decoded = (png, image)
        }
    }

    private func shown(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .frame(maxWidth: 360, maxHeight: 360)
            .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous)
                    .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.8)
            }
            .opensThing(attachment)
    }

    private var unavailable: some View {
        VStack(spacing: NativeAgentSpacing.xs) {
            Image(systemName: "exclamationmark.triangle").font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
            Text("Image unavailable").font(ShellType.labelMedium)
            Text(attachment.title).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: 160, height: 120)
        .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
        .plateWords()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Image attachment unavailable: " + attachment.title)
    }
}
