import AppKit
import Foundation
import ImageIO
import Quartz
import SwiftUI
import UniformTypeIdentifiers
import NativeAgentShared

// Blueprint: | `ThingOpening.swift` | Every thing the window shows opens: click and one that is a version of a piece in Make, as the body finds it by what was said of it, its verified place in Make (`findMade`), opens as that piece at that version wherever it is pressed, its small picture flying there (`MadeHand.show`); any other is looked at (the Look tab in Advanced, the Work pane in the HUD, in place of the conversation in Simple, with Close), bound to the conversation whose transcript drew it, as that renderer says, and opened in its own app instead when no window shows that conversation's look (a detached conversation that is not the open one), double-click to its own app, right-click ("Ask about this" first, in a conversation with the agent), drag out under its own name, a copy made for that name put in place whole, however many ask at once; the look (`WorkPaneLookView`) shows a picture on the one picture stage, a movie on its own (`MovieStage`), an area of either taken as what the next words are about, and any other file in Quick Look, and steps through the pictures it was opened among, by arrow key or button, the one before standing, with its own title and actions, only until the next is ready or cannot be read |

extension View {
    func opensThing(_ thing: FaceResolvedAttachment, among row: [FaceResolvedAttachment] = []) -> some View {
        modifier(OpensThing(thing: thing, row: row))
    }
}

extension InHand {
    init(_ thing: FaceResolvedAttachment) {
        self.init(thing.kind == TranscriptAttachmentKind.image.rawValue ? .picture : .file, line: thing.title, message: thing.message,
                  start: Place(block: thing.id))
        attachment = thing.attachment
        made = thing.made
    }
}

extension EnvironmentValues {
    @Entry var transcriptSession: String? = nil
    @Entry var pressesThing: FaceAction<Int>? = nil
}

private struct OpensThing: ViewModifier {
    let thing: FaceResolvedAttachment
    let row: [FaceResolvedAttachment]
    @Environment(AppModel.self) private var appModel
    @Environment(\.transcriptSession) private var session
    @Environment(\.asksAbout) private var asksAbout
    @Environment(\.layoutProfile) private var layoutProfile
    @State private var issue: String?
    @State private var perch = MadePerch()

    private var look: ThingOpening.Act {
        let simple = layoutProfile == SimpleViewMode.simple
        let shown = session == appModel.activeChatSessionId || simple && session?.hasPrefix("contact:") == true
        return .look(session, shown: shown, simple: simple)
    }

    private var held: InHand {
        InHand(thing)
    }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            content
                .background { MadePerchView(perch: perch) }
                .faceAction(\.pressesThing, { act($0 == 1 ? look : .app) })
                .contentShape(Rectangle())
                .pointerStyle(.link)
                .focusable(interactions: .activate)
                .onKeyPress(.space) { act(look); return .handled }
                .onKeyPress(.return) { act(look); return .handled }
                .onTapGesture(count: 2) { act(.app) }
                .onTapGesture { act(look) }
                .contextMenu { actions }
                .onDrag { ThingOpening.dragProvider(thing) { issue = $0 } }
                .help("Click to look; double-click to open")
                .accessibilityLabel(thing.title)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { act(look) }
                .accessibilityActions { actions }
            if let issue {
                Text(issue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let asksAbout {
            Button("Ask about this") { asksAbout(held) }
            Divider()
        }
        Button("Look") { act(look) }
        Button("Open") { act(.app) }
        Button("Show in Finder") { act(.finder) }
        Divider()
        Button("Copy") { act(.copy) }
    }

    private func act(_ act: ThingOpening.Act) {
        issue = nil
        let from = perch.onScreen()
        Task { @MainActor in
            do {
                if case .look = act, let made = try await ThingOpening.made(thing, client: appModel.client) {
                    let flight = MadeFlight(made.ref, ThingOpening.previewImage(thing), from: from)
                    var origin = held
                    origin.session = session
                    origin.page = "make"
                    origin.made = made
                    MadeHand.show(made.ref, version: String(made.version), flying: flight, origin: origin, appModel)
                } else { try await ThingOpening.perform(act, thing, among: row) }
            } catch { issue = error.localizedDescription }
        }
    }
}

@MainActor
enum ThingOpening {
    enum Act { case look(String?, shown: Bool, simple: Bool), app, finder, copy }

    static func returnTo(_ held: InHand, session: String, _ appModel: AppModel) {
        Task {
            do {
                let reply = try await appModel.client.act(.readMark(held, session: session))
                if case .make(let preview) = reply, var spot = held.spot {
                    if case .chat = spot.rendition, let revision = preview.revision { spot.rendition = .file(revision) }
                    let handle = preview.reference + "/" + preview.version
                    WorkPaneState.shared.spots[.piece(handle, spot.rendition)] = spot
                    MadeHand.show(preview.reference, version: preview.version, origin: held.made == nil ? nil : held, appModel)
                } else if case .attachments(let files) = reply, let thing = files.first {
                    let simple = appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.simple
                    try await perform(.look(session, shown: session == appModel.activeChatSessionId, simple: simple), thing, among: [thing])
                } else { throw reply.unexpected("the marked piece or attachment") }
            } catch { appModel.systemToasts.push(error: error.localizedDescription) }
        }
    }

    static func made(_ thing: FaceResolvedAttachment, client: any FaceClient) async throws -> MadeVersion? {
        guard let file = thing.resource else { return nil }
        let reply = try await client.act(.findMade(file, made: thing.made))
        if case .found(let made) = reply { return made }
        throw reply.unexpected("the piece lookup")
    }

    static func perform(_ act: Act, _ thing: FaceResolvedAttachment, among row: [FaceResolvedAttachment] = []) async throws {
        switch act {
        case .look(let session, let shown, let simple):
            let hud = HUDController.shared.isOn
            guard let session, shown else { return try await perform(.app, thing) }
            let row = row.filter { $0.id == thing.id || $0.made == nil }
            WorkPaneState.shared.userLook(thing, among: row, in: session, inPlace: simple && !hud)
            if hud { HUDController.shared.showWork(.look(id: thing.id)) }
            else if !simple { WorkPaneState.shared.userShow(.look(id: thing.id)) }
        case .app: try MacOpening.open(try await file(thing))
        case .finder: NSWorkspace.shared.activateFileViewerSelecting([try await url(thing)])
        case .copy:
            var objects: [NSPasteboardWriting] = []
            let copied = thing.resource == nil ? nil : try await file(thing)
            if thing.kind == "image", let image = copied.flatMap({ NSImage(contentsOf: $0) }) ?? previewImage(thing) { objects.append(image) }
            if let copied { objects.append(copied as NSURL) }
            guard !objects.isEmpty else {
                throw PartCallError(code: "attachment_unavailable", message: "This has no file or picture to copy yet. Your clipboard is as it was.")
            }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.writeObjects(objects) else {
                throw PartCallError(code: "clipboard_unavailable", message: "The Mac clipboard did not accept this.")
            }
        }
    }

    @concurrent nonisolated static func url(_ thing: FaceResolvedAttachment) async throws -> URL {
        if let resource = thing.resource { return try await TranscriptResource.url(resource) }
        if let failure = thing.failure { throw failure }
        return try previewFile(thing)
    }

    @concurrent nonisolated static func file(_ thing: FaceResolvedAttachment) async throws -> URL { try named(try await url(thing), thing) }

    @concurrent nonisolated static func opened(_ thing: FaceResolvedAttachment) async throws -> (url: URL, revision: String) {
        let url = try await file(thing)
        return (url, try revision(of: url))
    }

    nonisolated private static func named(_ url: URL, _ thing: FaceResolvedAttachment) throws -> URL {
        var name = thing.title.replacingOccurrences(of: "/", with: "-")
        guard thing.resource != nil, url.pathExtension.isEmpty, url.lastPathComponent != name, !name.isEmpty else { return url }
        if (name as NSString).pathExtension.isEmpty, thing.kind == "image", let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let kind = CGImageSourceGetType(source).flatMap({ UTType($0 as String)?.preferredFilenameExtension }) { name += "." + kind }
        return try copy(of: url, called: name)
    }

    nonisolated static func revision(of url: URL) throws -> String {
        let facts = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return [url.path, String(facts.fileSize ?? 0), String(facts.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)].joined(separator: " ")
    }

    nonisolated static func copy(of url: URL, called name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "NativeAgent-Look/" + SHA256Hex.of(Data(try revision(of: url).utf8)), directoryHint: .isDirectory)
        let copy = folder.appending(path: name)
        let files = FileManager.default
        guard !files.fileExists(atPath: copy.path) else { return copy }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let making = folder.appending(path: "." + UUID().uuidString)
        do {
            try files.copyItem(at: url, to: making)
            try files.moveItem(at: making, to: copy)
        } catch {
            try? files.removeItem(at: making)
            guard files.fileExists(atPath: copy.path) else { throw error }
        }
        return copy
    }

    static func previewImage(_ thing: FaceResolvedAttachment) -> NSImage? {
        thing.preview?.png.flatMap(NSImage.init(data:)) ?? thing.picture.flatMap { DecodedImages.held($0) }
    }

    static func dragProvider(_ thing: FaceResolvedAttachment, report: (String?) -> Void) -> NSItemProvider {
        report(nil)
        do {
            if let resource = thing.resource {
                let url = try named(try TranscriptResource.checkedURL(resource), thing)
                guard let provider = NSItemProvider(contentsOf: url) else {
                    throw PartCallError(code: "attachment_drag_unavailable", message: "The Mac could not prepare the granted attachment for dragging.")
                }
                return provider
            }
            if let failure = thing.failure { throw failure }
        } catch {
            report(error.localizedDescription)
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
                completion(nil, error)
                return nil
            }
            return provider
        }
        if let url = try? previewFile(thing), let provider = NSItemProvider(contentsOf: url) { return provider }
        return NSItemProvider(object: thing.title as NSString)
    }

    nonisolated private static func previewFile(_ thing: FaceResolvedAttachment) throws -> URL {
        guard let png = thing.preview?.png else {
            throw PartCallError(code: "attachment_unavailable", message: "This attachment has no file or preview to open yet.")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "NativeAgent-Look", directoryHint: .isDirectory)
        let contentFolder = folder.appending(path: SHA256Hex.of(png), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contentFolder, withIntermediateDirectories: true)
        let base = (thing.title as NSString).deletingPathExtension
        let name = String((base.isEmpty ? thing.id : base).replacingOccurrences(of: "/", with: "-").prefix(80))
        let url = contentFolder.appending(path: name + ".png")
        if !FileManager.default.fileExists(atPath: url.path) { try png.write(to: url, options: .atomic) }
        return url
    }
}

struct WorkPaneLookView: View {
    private struct Shown {
        let thing: FaceResolvedAttachment
        let url: URL?
        let revision: String?

        var runs: Bool { url.map { ThingShape.runs(type: $0.pathExtension) } == true }
        var isGIF: Bool { url?.pathExtension.lowercased() == "gif" }
        var isStill: Bool { (thing.kind == TranscriptAttachmentKind.image.rawValue || thing.shape?.kind == .picture) && !isGIF }
        @MainActor var standing: StandingPicture { .of("look/" + thing.id) }
        @MainActor var image: NSImage? {
            isStill && standing.gone == nil ? standing.image() ?? ThingOpening.previewImage(thing) : nil
        }
    }

    let thing: FaceResolvedAttachment?
    var close: (() -> Void)? = nil
    @State private var opened: (id: String, url: URL, revision: String)?
    @State private var stood: Shown?
    @State private var released: String?
    @Environment(AppModel.self) private var appModel
    @State private var issue: String?
    @FocusState private var focused: Bool

    private var row: [FaceResolvedAttachment] {
        guard let look = WorkPaneState.shared.look, look.thing.id == thing?.id else { return [] }
        return look.row
    }

    var body: some View {
        if let thing {
            let row = self.row, place = row.firstIndex { $0.id == thing.id } ?? 0
            let file = opened?.id == thing.id ? opened : nil
            let asked = Shown(thing: thing, url: file?.url, revision: file?.revision), gone = asked.standing.gone
            let ready = gone == nil && asked.url != nil && (!asked.isStill || asked.standing.current && asked.standing.image() != nil)
            let on = ready || gone != nil ? asked : stood ?? asked
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text(on.thing.title)
                        .font(ShellType.labelMedium)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    if row.count > 1 { PictureSteps(place: place, count: row.count) { _ = step($0) } }
                    Button("Show in Finder") { act(.finder, on.thing) }
                    Button("Open") { act(.app, on.thing) }
                        .help("Open in its app")
                    if let close { Button("Close", action: close) }
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .padding(.horizontal, NativeAgentShellLayout.roomGutter)

                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    if let gone {
                        Text(gone).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                    } else if let image = on.image {
                        let thing = on.thing
                        PictureStage(image: image, thing: thing.id, name: thing.title, file: { try await ThingOpening.file(thing) }, beside: close,
                                     touched: { focused = row.count > 1 }, holding: holding(on))
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                    } else if let url = on.url, on.runs {
                        MovieStage(url: url, plays: true, holding: holding(on)).id(on.thing.id)
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                    } else if let url = on.url, !on.isStill {
                        ThingQuickLook(url: url)
                            .onDrag { ThingOpening.dragProvider(on.thing) { issue = $0 } }
                    } else {
                        ShellLoadingState(text: "Opening the preview…")
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                            .frame(maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: gone == nil ? .center : .topLeading)
                if let issue, issue != gone {
                    Text(issue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                }
            }
            .padding(.bottom, NativeAgentShellLayout.roomGutter)
            .focusable(row.count > 1)
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-1) }
            .onKeyPress(.rightArrow) { step(1) }
            .onChange(of: ready ? thing.id + (asked.url?.path ?? "") : nil, initial: true) { _, now in if now != nil { stood = asked } }
            .onChange(of: gone) { _, now in if now != nil { stood = nil } }
            .task(id: thing.id) {
                if row.count > 1 { focused = true }
                issue = nil
                await read(thing)
            }
        } else {
            NativeEmptyState(title: "Nothing open to look at", detail: "Click a picture or file in our chat and I'll show it here.")
        }
    }

    private func holding(_ display: Shown) -> SpotHolding? {
        let thing = display.thing, work = WorkPaneState.shared
        guard let session = work.look?.session, session == appModel.activeChatSessionId,
              let stamp = display.revision, !thing.message.isEmpty || thing.mark != nil else { return nil }
        let rendition = thing.mark?.spot?.rendition ?? .file(stamp)
        let key: WorkPaneState.Mark
        if let piece = thing.mark?.madePiece { key = .piece(piece.reference + "/" + piece.version, rendition) }
        else { key = .attachment(session, thing.message, thing.attachment ?? thing.id, rendition) }
        var origin = thing.mark ?? InHand(thing)
        origin.session = origin.session ?? session
        let held = origin
        let initial = thing.mark?.spot
        return SpotHolding(spot: (released == thing.id ? nil : initial) ?? work.spots[key], pressing: { _ in }) { now in
            released = thing.id
            var mark = now
            mark?.rendition = rendition
            work.spots[key] = mark
            if let mark { appModel.bringTyping(with: held.pointing(at: mark)) }
        }
    }

    private func read(_ thing: FaceResolvedAttachment) async {
        let standing = StandingPicture.of("look/" + thing.id)
        do {
            let (url, revision) = try await ThingOpening.opened(thing)
            guard !Task.isCancelled else { return }
            standing.hear(revision)
            opened = (thing.id, url, try InHand.Rendition.revision(of: url))
        } catch {
            if !Task.isCancelled { standing.letGo(error.localizedDescription) }
            return
        }
        guard Shown(thing: thing, url: opened?.url, revision: opened?.revision).isStill else { return }
        await standing.show(.init(side: MadePictures.whole)) {
            let (url, revision) = try await ThingOpening.opened(thing)
            return StandingPicture.Source(revision: revision) { size in
                try await DecodedImages.picture(at: url, side: size.side)
            }
        }
    }

    private func step(_ by: Int) -> KeyPress.Result {
        guard row.count > 1 else { return .ignored }
        WorkPaneState.shared.userStepLook(by)
        return .handled
    }

    private func act(_ act: ThingOpening.Act, _ thing: FaceResolvedAttachment) {
        issue = nil
        Task { @MainActor in
            do { try await ThingOpening.perform(act, thing) }
            catch { issue = error.localizedDescription }
        }
    }
}

struct ThingQuickLook: NSViewRepresentable {
    let url: URL
    var plays = true
    var ready: @MainActor () -> Void = {}

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = plays
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        let ready = ready
        Task { ready() }
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
