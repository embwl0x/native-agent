import AppKit
import Foundation
import ImageIO
import Observation
import NativeAgentShared
import QuickLookThumbnailing
import SwiftUI
import WebKit
// Blueprint: | `QuietCaptureSession.swift` | Read-only capture assets, a conversation's page pressed from the rows this window holds once they are what the body last said, the small pictures of the made pieces a wall or a page's strip shows first, the knowledge map laid out before it is drawn, native preview completion receipts and scoped resource settlement |

@MainActor
final class QuietCaptureSession {
    let pane: WorkPaneSnapshot?
    struct HeldMake {
        var image: NSImage?
        var table: SheetTable?
        var board: BoardDocument?
        var resources: [FaceResourceAccess.Opened] = []
    }
    private(set) var make: MakePreviewFace?
    private var makes: [String: HeldMake] = [:]
    private(set) var screenData: Data?
    private(set) var screenImage: NSImage?
    private(set) var attachmentImages: [String: NSImage] = [:]
    private(set) var graph: KGMap?
    private var shelf: MakeShelfFace?
    private var sense: SenseViewFace?
    private var web: [QuietWebCapture] = []
    private var thumbnails: [QuietThumbnailCapture] = []
    let page: String?
    let pageFace: PartFaceSnapshot?
    let pageSessions = FacePageSessions()
    private var pieces: Set<String> = []
    private var observed: [UUID] = []
    private var client: (any FaceClient)?
    private var closed = false
    private let session: String?
    private(set) var printed: (reader: UUID, page: TranscriptPressStep)?
    private var print: HeldPrint?
    private var conversation: HeldConversation?
    private var attachmentReads: [String: FaceResolvedAttachment] = [:]

    init(pane: WorkPaneSnapshot?, session: String?, page: String? = nil, pageFace: PartFaceSnapshot? = nil) {
        self.pane = pane; self.session = session; self.page = page
        self.pageFace = pageFace
    }

    private func laid(_ appModel: AppModel) -> [(reference: String, version: String)] {
        guard let page else { return [] }
        return FacePageView.snapshot(page, appModel: appModel, capture: self)?.drawnFace?.sections
            .compactMap { $0.block.flatMap(FacePageView.piece) } ?? []
    }

    private func strips(_ appModel: AppModel) -> Bool {
        guard let page else { return false }
        return FacePageView.snapshot(page, appModel: appModel, capture: self)?.drawnFace?.sections.contains { $0.block?.isMade == true } == true
    }

    private func read(_ key: FaceKey, _ appModel: AppModel) async throws {
        let id = UUID()
        client = appModel.client
        observed.append(id)
        try FaceWindowReply.check(try await appModel.client.act(.observe(id: id, demand: .key(key))))
    }

    private func hang(_ tiles: some Collection<MadeLayout.Tile>, _ appModel: AppModel) async throws {
        for tile in tiles {
            let size = MadePictures.size(tile.version, side: MadePictures.side(for: tile.frame.size), dark: AppearanceController.shared.isDark)
            await MadePictures.of(tile.version.handle).show(size, once: true, MadePictures.read(tile.version, client: appModel.client))
            try Task.checkCancellation()
        }
    }

    func held(_ preview: MakePreviewFace) -> HeldMake? { makes[Self.key(preview.reference, preview.version)] }
    private static func key(_ reference: String, _ version: String) -> String { reference + "\n" + version }

    func prepare(appModel: AppModel, size: CGSize, drawsGraph: Bool) async throws {
        if let session {
            if let bytes = appModel.turnFace(for: session)?.preview?.imageData {
                screenData = bytes
                screenImage = try await Self.decode(bytes)
            }
            let (held, paragraphs) = try await drawn(session, in: appModel.picture, size: size)
            let imageIDs = Set(paragraphs.flatMap { paragraph -> [String] in
                switch paragraph.block.kind {
                case .attachment(.image): [paragraph.block.id]
                case .attachment(.images(let message, let indices)):
                    indices.map { TranscriptAttachmentKind.image.blockID(messageID: message, index: $0) }
                default: []
                }
            })
            for attachment in imageIDs.compactMap({ held.thing($0) }) {
                attachmentReads[attachment.id] = attachment
                if attachment.isGone { continue }
                if let failure = attachment.failure { throw failure }
                guard let resource = attachment.resource else { continue }
                let bytes = try await TranscriptResource.bytes(resource)
                attachmentImages[attachment.id] = try await Self.decode(bytes)
            }
        }
        for piece in laid(appModel) where makes[Self.key(piece.reference, piece.version)] == nil {
            let key = FaceKey.makePreview(reference: piece.reference, version: piece.version)
            var preview = appModel.face.slot(key).value(as: MakePreviewFace.self)
            if preview?.state != .ready {
                try await read(key, appModel)
                let changes = Observations { appModel.face.slot(key).value(as: MakePreviewFace.self) }
                for await value in changes {
                    try Task.checkCancellation()
                    preview = value
                    if let state = value?.state, try Self.ready(state) { break }
                }
                try Task.checkCancellation()
            }
            guard let preview, try Self.ready(preview.state) else { continue }
            makes[Self.key(piece.reference, piece.version)] = try await hold(preview, size: size)
            pieces.insert(Self.key(piece.reference, piece.version))
        }
        if strips(appModel) {
            if appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.state != .ready {
                try await read(.makeShelf, appModel)
                let changes = Observations { appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.state }
                for await state in changes {
                    try Task.checkCancellation()
                    if let state, try Self.ready(state) { break }
                }
                try Task.checkCancellation()
            }
            let pieces = appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.pieces ?? []
            try await hang(MadeLayout(strip: pieces, width: size.width).tiles, appModel)
        }
        if drawsGraph, let graph = appModel.face.slot(.knowledgeGraph).value(as: KnowledgeGraphFace.self), graph.state == .ready {
            self.graph = await KGMap.laidOut(.init(entities: graph.entities, edges: graph.edges), known: KGMapPlace.spots)
            try Task.checkCancellation()
        }
        guard let pane, pane.isVisible else { return }
        guard let sense = appModel.face.slot(.senseView).value(as: SenseViewFace.self) else {
            throw Self.failure("The Work pane has no prepared Sense reading.")
        }
        self.sense = sense
        if pane.tab == "sense", !(try Self.ready(sense.state)) { return }
        guard pane.tab == "make" else { return }
        guard let shelf = appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self) else {
            throw Self.failure("The Make shelf has no prepared reading.")
        }
        self.shelf = shelf
        guard try Self.ready(shelf.state) else { return }
        guard let reference = pane.reference else {
            let layout = MadeLayout(wall: shelf.pieces, width: WorkPane.floorWidth - WorkPane.inset.leading - WorkPane.inset.trailing)
            try await hang(layout.tiles(from: 0, to: size.height), appModel)
            return try validate(appModel: appModel)
        }
        guard let version = (pane.version == nil ? shelf.versions : shelf.all).last(where: { $0.reference == reference && (pane.version == nil || $0.version == pane.version) }),
              let preview = appModel.face.slot(.makePreview(reference: reference, version: version.version)).value(as: MakePreviewFace.self) else {
            throw Self.failure("The selected Make version has no prepared preview.")
        }
        guard try Self.ready(preview.state) else { return }
        make = preview
        makes[Self.key(preview.reference, preview.version)] = try await hold(preview, size: size)
        try Task.checkCancellation()
        try validate(appModel: appModel)
    }

    private func drawn(_ session: String, in picture: HeldPicture, size: CGSize) async throws -> (HeldConversation, [TranscriptRenderedParagraph]) {
        let held = picture.conversation(session)
        let print = HeldPrint(held, presentation: "chat", openingParagraphs: 120, geometry: TranscriptReaderGeometry(
            reader: UUID(), width: min(Double(NativeAgentSpacing.chatRoomWidth), size.width), scale: 1, viewportHeight: size.height),
            press: picture.press)
        (self.print, conversation) = (print, held)
        held.join(print.id)
        for await _ in Observations({ held.stamp }) {
            try Task.checkCancellation()
            if let issue = held.issue { throw Self.failure(issue) }
            if held.isCurrent { break }
        }
        try Task.checkCancellation()
        print.give()
        guard let page = await print.next(0) else { throw CancellationError() }
        try Task.checkCancellation()
        if let issue = page.issue { throw Self.failure(issue) }
        printed = (print.id, page)
        return (held, page.edits.flatMap(\.inserted))
    }

    private func hold(_ preview: MakePreviewFace, size: CGSize) async throws -> HeldMake {
        var held = HeldMake()
        do {
            for grant in preview.resources {
                held.resources.append(try await FaceResourceAccess.resolve(grant))
                try Task.checkCancellation()
            }
            guard let first = held.resources.first else {
                if let text = preview.text {
                    if preview.kind == BoardDocument.type { held.board = try BoardDocument(text) }
                    return held
                }
                throw Self.failure("The Make preview has no granted resource or prepared text.")
            }
            switch preview.kind {
            case "image":
                held.image = try await Self.decode(try await FaceResourceAccess.bytes(first.url))
            case Reel.type:
                held.image = NSImage(cgImage: try await MadePictures.reel(preview, side: Int(max(size.width, size.height))), size: .zero)
            case "web" where !preview.isPicture:
                guard held.resources.dropFirst().first != nil else { throw Self.failure("The Make mockup has no granted resource folder.") }
            case "file", "web":
                if BoardDocument.isBoard(type: first.url.pathExtension) {
                    held.board = try await BoardFile.read(first.url)
                    break
                }
                if let delimiter = SheetTable.delimiter(type: first.url.pathExtension),
                   let table = try await MakeSheetFile.table(first.url, delimiter: delimiter) {
                    held.table = table
                    break
                }
                let read = QuietThumbnailCapture(file: first.url, size: size)
                thumbnails.append(read)
                held.image = NSImage(cgImage: try await read.read(), size: .zero)
            default: throw Self.failure("The Make preview supplied no supported native rendering kind.")
            }
            guard !closed else { throw CancellationError() }
            return held
        } catch {
            for resource in held.resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func validate(appModel: AppModel) throws {
        guard !closed else { throw CancellationError() }
        if let session {
            guard appModel.activeChatSessionId == session else { throw Self.failure("The captured conversation changed during preparation.") }
            guard appModel.turnFace(for: session)?.preview?.imageData == screenData else {
                throw Self.failure("The conversation's screen preview changed during preparation.")
            }
            for (id, attachment) in attachmentReads where conversation?.thing(id) != attachment {
                throw Self.failure("A captured image attachment changed during preparation.")
            }
        }
        if let pane, WorkPaneState.shared.snapshot(appModel: appModel) != pane {
            throw Self.failure("The Work pane selection changed while its capture was being prepared.")
        }
        if let shelf, appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self) != shelf {
            throw Self.failure("The Make shelf changed while its capture was being prepared.")
        }
        if let make, appModel.face.slot(.makePreview(reference: make.reference, version: make.version)).value(as: MakePreviewFace.self) != make {
            throw Self.failure("The Make preview changed while its capture was being prepared.")
        }
        if page != nil, Set(laid(appModel).map { Self.key($0.reference, $0.version) }) != pieces {
            throw Self.failure("The page's pieces changed while its capture was being prepared.")
        }
        if let sense, pane?.tab == "sense", appModel.face.slot(.senseView).value(as: SenseViewFace.self) != sense {
            throw Self.failure("The Sense view changed while its capture was being prepared.")
        }
    }

    func register(_ view: WKWebView, cancel: @escaping @MainActor () -> Void) -> QuietWebCapture {
        let receipt = QuietWebCapture(view: view, stop: cancel)
        web.append(receipt)
        if closed { receipt.close() }
        return receipt
    }

    func images(in hosting: NSView) async throws -> [(CGRect, NSImage)] {
        var images: [(CGRect, NSImage)] = []
        let receipts = web
        for receipt in receipts {
            let image = try await receipt.image()
            try Task.checkCancellation()
            guard receipt.view.isDescendant(of: hosting) else { throw Self.failure("A native preview left its capture layout.") }
            images.append((receipt.view.convert(receipt.view.bounds, to: hosting), NSImage(cgImage: image, size: .zero)))
        }
        guard receipts.elementsEqual(web, by: { $0 === $1 }) else {
            throw Self.failure("The native preview layout changed while its capture was being prepared.")
        }
        return images
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let print, let conversation {
            print.close()
            conversation.leave(print.id)
        }
        for thumbnail in thumbnails { thumbnail.cancel() }
        thumbnails.removeAll()
        for receipt in web { receipt.close() }
        web.removeAll()
        for held in makes.values {
            for resource in held.resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }
        }
        makes.removeAll()
        if let client {
            let ids = observed
            Task { for id in ids { _ = try? await client.act(.unobserve(id: id)) } }
        }
        observed.removeAll()
    }

    @concurrent static func decode(_ data: Data) async throws -> sending NSImage {
        let options = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw PartCallError(code: "capture_image_unreadable", message: "The captured image could not be decoded.")
        }
        return NSImage(cgImage: image, size: .zero)
    }

    private static func ready(_ state: FaceReadState) throws -> Bool {
        switch state {
        case .ready: return true
        case .unavailable(let failure): throw failure
        case .waiting: return false
        }
    }
    static func failure(_ message: String) -> PartCallError { .init(code: "capture_preview_unavailable", message: message) }
}

@MainActor
final class QuietWebCapture {
    let view: WKWebView
    private let stop: @MainActor () -> Void
    private var loaded = false
    private var requested = false
    private var closed = false
    private var result: Result<CGImage, Error>?
    private var continuation: CheckedContinuation<CGImage, Error>?

    init(view: WKWebView, stop: @escaping @MainActor () -> Void) {
        self.view = view
        self.stop = stop
    }
    func navigationFinished() { loaded = true; snapshotIfReady() }
    func failed(_ error: Error) { finish(.failure(error)) }

    func image() async throws -> CGImage {
        try Task.checkCancellation()
        if let result { return try result.get() }
        guard continuation == nil else { throw QuietCaptureSession.failure("The native preview already has a capture reader.") }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                snapshotIfReady()
            }
        } onCancel: { Task { @MainActor in self.close() } }
    }

    private func snapshotIfReady() {
        guard loaded, continuation != nil, !requested, result == nil else { return }
        requested = true
        guard view.bounds.width.isFinite, view.bounds.height.isFinite, view.bounds.width > 0, view.bounds.height > 0 else {
            failed(QuietCaptureSession.failure("The native web preview has no laid-out viewport.")); return
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = view.bounds
        configuration.afterScreenUpdates = true
        view.takeSnapshot(with: configuration) { [weak self] image, error in
            guard let self else { return }
            if let error { failed(error); return }
            guard let bitmap = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                failed(QuietCaptureSession.failure("WebKit returned no preview bitmap.")); return
            }
            finish(.success(bitmap))
        }
    }

    private func finish(_ result: Result<CGImage, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
    func close() {
        guard !closed else { return }
        closed = true
        finish(.failure(CancellationError()))
        view.stopLoading()
        stop()
    }
}

@MainActor
private final class QuietThumbnailCapture {
    private let request: QLThumbnailGenerator.Request
    private let result = ContinuationOnce<Result<CGImage, Error>>()
    init(file: URL, size: CGSize) {
        request = .init(fileAt: file, size: size, scale: 1, representationTypes: .thumbnail)
        request.iconMode = false
    }
    func read() async throws -> CGImage {
        try Task.checkCancellation()
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable [result] representation, error in
            if let error { result.resume(.failure(error)) }
            else if let representation, representation.type == .thumbnail { result.resume(.success(representation.cgImage)) }
            else { result.resume(.failure(PartCallError(code: "capture_quicklook_unavailable", message: "Quick Look supplied no artifact thumbnail."))) }
        }
        return try await result.wait(cancellingWith: .failure(CancellationError())) {
            Task { @MainActor in self.cancel() }
        }.get()
    }

    func cancel() {
        QLThumbnailGenerator.shared.cancel(request)
        result.resume(.failure(CancellationError()))
    }
}
