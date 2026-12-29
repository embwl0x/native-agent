import Foundation
import SwiftUI
import AppKit
import ImageIO
import NativeAgentShared

// Blueprint: | `MessageAttachments.swift` | Granted transcript resources: pictures, and the first picture of a movie, a document, a page or a 3D object, alive over it while it is seen (`MessageAliveView`), drawn from their own file at the size they are shown, their place held at that size until then, file chips, off-main bookmark resolution, and pictures (bytes or a granted file, a drawing at the size asked) decoded off main once and held |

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

enum PictureSource: Equatable, Sendable {
    case bytes(Data), file(ResourceGrant)

    var key: NSObject {
        switch self {
        case .bytes(let data): data as NSData
        case .file(let grant): grant.id as NSUUID
        }
    }
}

extension FaceResolvedAttachment {
    var picture: PictureSource? { resource.map(PictureSource.file) ?? preview?.png.map(PictureSource.bytes) }
}

@MainActor
enum DecodedImages {
    private static let images: NSCache<NSObject, NSImage> = {
        let images = NSCache<NSObject, NSImage>()
        images.totalCostLimit = 128 * 1024 * 1024
        return images
    }()
    private static var decoding: [NSObject: Task<CGImage?, Never>] = [:]

    static func rest() { images.removeAllObjects() }

    static func held(_ source: PictureSource) -> NSImage? { held(source.key) }

    static func held(_ key: NSObject) -> NSImage? { images.object(forKey: key) }

    static func drop(_ key: NSObject) { images.removeObject(forKey: key) }

    static func keep(_ image: NSImage, for key: NSObject) {
        images.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
    }

    static func image(_ source: PictureSource) async -> NSImage? {
        if let image = held(source) { return image }
        let key = source.key
        let work = decoding[key] ?? Task {
            defer { decoding[key] = nil }
            return await decode(source)
        }
        decoding[key] = work
        guard let pixels = await work.value else { return nil }
        if let image = held(key) { return image }
        let image = NSImage(cgImage: pixels, size: .zero)
        keep(image, for: key)
        return image
    }

    @concurrent nonisolated private static func decode(_ source: PictureSource) async -> CGImage? {
        let side = Int(MessageLocalImageAttachmentView.side) * 2
        switch source {
        case .bytes(let data):
            return CGImageSourceCreateWithData(data as CFData, nil).flatMap { TranscriptAttachmentPreview.thumbnail(from: $0, maxDimension: side) }
        case .file(let grant):
            return try? await picture(in: grant, side: side)
        }
    }

    @concurrent nonisolated static func picture(in grant: ResourceGrant, side: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let url = try TranscriptResource.checkedURL(grant)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try await seen(at: url, type: (grant.name as NSString).pathExtension, side: side)
    }

    @concurrent nonisolated static func picture(at url: URL, side: Int) async throws -> CGImage {
        try await seen(at: url, type: url.pathExtension, side: side)
    }

    @concurrent nonisolated private static func seen(at url: URL, type: String, side: Int) async throws -> CGImage {
        guard let kind = ThingShape.Kind(type: type), kind != .picture else { return try drawn(at: url, type: type, side: side) }
        return try await Sight.first(of: url, type: type, side: side)
    }

    nonisolated private static func drawn(at url: URL, type: String, side: Int) throws -> CGImage {
        let drawn: CGImage?
        if type.lowercased() == "svg", let drawing = NSImage(contentsOf: url), drawing.size.width > 0, drawing.size.height > 0 {
            let scale = CGFloat(side) / max(drawing.size.width, drawing.size.height)
            let size = CGSize(width: max(1, drawing.size.width * scale), height: max(1, drawing.size.height * scale))
            let canvas = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let canvas {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
                drawing.draw(in: CGRect(origin: .zero, size: size))
                NSGraphicsContext.restoreGraphicsState()
            }
            drawn = canvas?.makeImage()
        } else {
            drawn = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { TranscriptAttachmentPreview.thumbnail(from: $0, maxDimension: side) }
        }
        guard let drawn else { throw PartCallError(code: "image_decode_failed", message: "I couldn't decode this image.") }
        return drawn
    }
}

struct MessageAttachmentChipView: View {
    let attachment: FaceResolvedAttachment
    var place = FindMarks.Kind.title
    @Environment(\.findMarks) private var found

    @Environment(\.asksAbout) private var asksAbout

    var body: some View {
        if attachment.folder == true {
            if let asksAbout {
                Button { asksAbout(InHand(attachment)) } label: { label }
                    .buttonStyle(.shellPlain)
                    .help("Ask about this folder on this Mac")
            } else { label }
        } else { label.opensThing(attachment) }
    }

    private var label: some View {
        Label { Text(attachment.title, found: found, place).landsFound(found, place) } icon: { Image(systemName: attachment.folder == true ? "folder" : "doc") }
            .font(ShellType.labelMedium).lineLimit(found?.landing(at: place) == nil ? 1 : 3).truncationMode(.middle)
            .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
            .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
            .plateWords()
    }
}

struct MessageLocalImageAttachmentView: View {
    nonisolated static let side: CGFloat = 360
    let attachment: FaceResolvedAttachment
    var among: [FaceResolvedAttachment] = []
    var grouped = false
    var fills = false
    var inSight = false
    @Environment(\.quietCaptureSession) private var capture
    @State private var read: (source: PictureSource, image: NSImage?)?

    var body: some View {
        let source = capture == nil ? attachment.picture : nil
        let own = read.flatMap { $0.source == source ? $0 : nil }
        Group {
            if let image = capture.map({ $0.attachmentImages[attachment.id] }) ?? own?.image ?? source.flatMap({ DecodedImages.held($0) }) {
                fitted(Image(nsImage: image).resizable(), attachment.pixels ?? image.size)
                    .overlay { if let shape = attachment.shape, shape.moves { MessageAliveView(attachment: attachment, shape: shape, inSight: inSight) } }
                    .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous)
                            .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.8)
                    }
                    .opensThing(attachment, among: among)
            } else if source != nil, own == nil {
                fitted(Color.clear, attachment.pixels ?? CGSize(width: 4, height: 3))
                    .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
                    .accessibilityLabel("Reading the image: " + attachment.title)
            } else if attachment.kind == TranscriptAttachmentKind.image.rawValue {
                unavailable
            } else { MessageAttachmentChipView(attachment: attachment) }
        }
        .task(id: source) {
            guard let source else { return }
            let image = await DecodedImages.image(source)
            guard !Task.isCancelled else { return }
            read = (source, image)
        }
    }

    @ViewBuilder private func fitted(_ content: some View, _ size: CGSize) -> some View {
        if fills {
            Color.clear.overlay { content.aspectRatio(size, contentMode: .fill) }.clipped()
        } else {
            let scale = Self.side / max(size.width, size.height, 1)
            content.aspectRatio(size, contentMode: .fit)
                .frame(maxWidth: size.width * scale, maxHeight: size.height * scale)
        }
    }

    private var unavailable: some View {
        VStack(spacing: NativeAgentSpacing.xs) {
            Image(systemName: "exclamationmark.triangle").font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
            if !fills && !grouped {
                Text("Image unavailable").font(ShellType.labelMedium)
                Text(attachment.title).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(width: fills || grouped ? nil : 160, height: fills || grouped ? nil : 120)
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills ? .infinity : nil)
        .help("Image unavailable: " + attachment.title)
        .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
        .plateWords()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Image attachment unavailable: " + attachment.title)
    }
}

private struct MessageAliveView: View {
    let attachment: FaceResolvedAttachment
    let shape: ThingShape
    let inSight: Bool
    @Environment(\.chatStage) private var chatStage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.quietCaptureSession) private var capture
    @Environment(\.pressesThing) private var press
    @State private var uncovered = false
    @State private var opened: FaceResourceAccess.Opened?

    private var seen: Bool { inSight && uncovered && chatStage.shown && !quietOffscreenRead && capture == nil }

    var body: some View {
        ThingAlive(shape, file: seen ? opened?.url : nil, shown: seen) { press?($0) }
            .background { FaceWindowWatch(shown: $uncovered) }
            .task(id: seen ? attachment.resource : nil) {
                letGo()
                guard seen, let grant = attachment.resource, let made = try? await FaceResourceAccess.resolve(grant) else { return }
                if Task.isCancelled { if made.scoped { made.url.stopAccessingSecurityScopedResource() } } else { opened = made }
            }
            .onDisappear { letGo() }
    }

    private func letGo() {
        if let opened, opened.scoped { opened.url.stopAccessingSecurityScopedResource() }
        opened = nil
    }
}
