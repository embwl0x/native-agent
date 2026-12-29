import AppKit
import NativeAgentShared
import QuickLookThumbnailing
import SwiftUI
// Blueprint: | `MadePictures.swift` | `MadePictures`: how one made version's picture is read for the window's `StandingPicture`: from the open preview or a grant asked of the body for this read, at the size it is drawn: a picture decoded, a video, a sound's wave, a document, a page or a 3D model as `Sight` first sees it, a film of places as its first place with a take, a whiteboard's cards, a table's first rows, a view's rows as they stand; and what the body says of a version, its file changed, unreadable or off the shelf, told to that one picture |

@MainActor
enum MadePictures {
    nonisolated static let whole = 4096
    nonisolated static let drawnSize = CGSize(width: 480, height: 360)
    private static let sides = [256, 512, 1024]
    private static let family = "made/"

    static func side(for size: CGSize) -> Int {
        let pixels = max(size.width, size.height) * (NSScreen.main?.backingScaleFactor ?? 2)
        return sides.first { CGFloat($0) >= pixels } ?? sides[sides.count - 1]
    }

    static func of(_ handle: String) -> StandingPicture { StandingPicture.of(family + handle) }

    static func size(_ version: FaceMakeVersion, side: Int, dark: Bool) -> StandingPicture.Size {
        .init(side: side, dark: dark && (version.changesByHand && !version.isReel || version.isView))
    }

    static func read(_ version: FaceMakeVersion, client: any FaceClient) -> StandingPicture.Read {
        {
            let key = FaceKey.makePreview(reference: version.reference, version: version.version)
            let preview = client.face.slot(key).value(as: MakePreviewFace.self)
            if case .unavailable(let failure)? = preview?.state { throw failure }
            let made: MakePreviewFace
            if let preview, preview.state == .ready {
                made = preview
            } else {
                made = try await granted(version, client: client)
            }
            return StandingPicture.Source(revision: try revision(of: made).get()) { size in
                try await image(of: version, made, side: size.side, dark: size.dark)
            }
        }
    }

    static func hear(_ preview: MakePreviewFace?) {
        guard let preview else { return }
        let picture = of(preview.reference + "/" + preview.version)
        switch preview.state {
        case .ready:
            switch revision(of: preview) {
            case .success(let stamp): picture.hear(stamp)
            case .failure(let issue): picture.letGo(issue.localizedDescription)
            }
        case .unavailable(let failure): picture.letGo(failure.localizedDescription)
        case .waiting: break
        }
    }

    static func hear(_ shelf: [String]) {
        StandingPicture.letGo(of: family, except: Set(shelf.map { family + $0 }), saying: "This isn't on my Make shelf any more.")
    }

    static func revision(of preview: MakePreviewFace) -> Result<String, PartCallError> {
        guard !preview.resources.isEmpty else { return .failure(missing) }
        guard let revision = preview.revision, !revision.isEmpty else {
            return .failure(PartCallError(code: "make_revision_missing", message: "I couldn't identify this file's revision."))
        }
        return .success(revision)
    }

    private static let missing = PartCallError(code: "make_file_missing", message: "I did not share this piece's file with the window.")

    static func granted(_ version: FaceMakeVersion, client: any FaceClient) async throws -> MakePreviewFace {
        let reply = try await client.act(.readMake(reference: version.reference, version: version.version))
        guard case .make(let made) = reply else { throw reply.unexpected("the requested piece") }
        guard !made.resources.isEmpty else { throw missing }
        return made
    }

    private static func image(of version: FaceMakeVersion, _ made: MakePreviewFace, side: Int, dark: Bool) async throws -> CGImage {
        let grant = made.resources[0]
        if version.isPicture { return try await DecodedImages.picture(in: grant, side: side) }
        if version.kind == BoardDocument.type { return try drawn(MadeBoardPicture(document: try await BoardFile.read(grant)), side: side, dark: dark) }
        if version.isView { return try drawn(MadeViewPicture(document: try await BoardFile.read(grant)), side: side, dark: dark) }
        if version.isReel { return try await reel(made, side: side) }
        if version.changesByHand, let table = try await MakeSheetFile.read(grant) {
            return try drawn(MadeTablePicture(table: table), side: side, dark: dark)
        }
        return try await looked(at: grant, type: version.type, beside: version.kind == "web" ? made.resources.dropFirst().first : nil, side: side)
    }

    private static func drawn(_ view: some View, side: Int, dark: Bool) throws -> CGImage {
        let renderer = ImageRenderer(content: view.frame(width: drawnSize.width, height: drawnSize.height)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = CGFloat(side) / drawnSize.width
        guard let image = renderer.cgImage else {
            throw PartCallError(code: "make_picture_unavailable", message: "I couldn't draw a picture of this piece.")
        }
        return image
    }

    @concurrent nonisolated static func reel(_ made: MakePreviewFace, side: Int) async throws -> CGImage {
        let takes = try await ReelTakes.opened(made)
        defer { withExtendedLifetime(takes) {} }
        return try await Sight.first(of: takes.reel, type: Reel.type, takes: takes.files, side: side)
    }

    @concurrent nonisolated private static func looked(at grant: ResourceGrant, type: String?, beside: ResourceGrant?, side: Int) async throws -> CGImage {
        let opened = try await FaceResourceAccess.resolve(grant)
        defer { if opened.scoped { opened.url.stopAccessingSecurityScopedResource() } }
        guard let type, Sight.isSeen(type: type) else { return try await page(at: opened.url, side: side) }
        let folder: FaceResourceAccess.Opened? = if let beside { try await FaceResourceAccess.resolve(beside) } else { nil }
        defer { if let folder, folder.scoped { folder.url.stopAccessingSecurityScopedResource() } }
        return try await Sight.first(of: opened.url, type: type, folder: folder?.url, side: side)
    }

    @concurrent nonisolated private static func page(at file: URL, side: Int) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
        return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }
}

extension FaceMakeVersion {
    var isPicture: Bool { kind == "image" || type == "svg" }

    var noun: String {
        if isPicture { return "picture" }
        if kind == BoardDocument.type { return "whiteboard" }
        if isReel { return "film" }
        if changesByHand { return "table" }
        if isView { return "view" }
        if type.flatMap(ThingShape.Kind.init(type:)) == .sound { return "sound" }
        if seconds != nil { return "video" }
        if type.map(SolidScene.types.contains) == true { return "3D model" }
        return kind == "web" ? "page" : "document"
    }

    var shape: CGSize {
        if let width, let height, width > 0, height > 0 { return CGSize(width: width, height: height) }
        return noun == "document" ? CGSize(width: 17, height: 22) : MadePictures.drawnSize
    }
}

private struct MadeBoardPicture: View {
    let document: BoardDocument

    var body: some View {
        Canvas { context, size in
            BoardPainter.paint(&context, palette: BoardPalette.paint(textScale: 1), size: size, document: document,
                               camera: BoardGeometry(textScale: 1).fit(document, in: size, minimumScale: 0), chosen: nil, joining: nil, cards: [:], textScale: 1)
        }
        .background(TodayPalette.sheetFill)
    }
}

private struct MadeTablePicture: View {
    let table: SheetTable

    var body: some View {
        let rows = table.rows.prefix(9).map { $0.fields.prefix(4).map(\.value) }
        Grid(alignment: .leading, horizontalSpacing: NativeAgentSpacing.md, verticalSpacing: NativeAgentSpacing.md) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { cell in
                        Text(rows[row][cell]).lineLimit(1).fontWeight(row == 0 ? .semibold : .regular)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .font(.system(size: 19))
        .foregroundStyle(NativeAgentShell.text)
        .padding(NativeAgentSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TodayPalette.sheetFill)
    }
}
