import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
import WebKit
// Blueprint: | `WorkPaneMakeView.swift` | The Make page wherever it is shown (`WorkPaneMakeView`): the wall of what the agent made, one piece open over it in the same room; a piece's granted preview by itself, or the live view it is (`MadeView`), which reports for its own version that it is drawn or why it did not load, with Try again, a mockup held for the live pane it stands in (`MakeMockup`, by `FaceSourcePages`), and the Make read status |

extension MakePreviewFace {
    var isPicture: Bool {
        kind == "image" || type == "svg"
    }
}

struct WorkPaneMakeView: View {
    let ref: String?
    @Environment(AppModel.self) private var appModel
    @Environment(\.hudPane) private var hudPane
    @State private var observed: String?

    var body: some View {
        let shelf = appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self), pieces = shelf?.pieces ?? []
        MadeRoom(piece: ref, choose: choose) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    MakeReadStatus(state: shelf?.state, reading: "Reading what I've made…", observed: observed)
                    if shelf?.state == .ready, let issue = MakeShelfFace.unread(shelf?.incomplete?.count ?? 0) {
                        Text(issue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
                    }
                }
                .padding(.horizontal, WorkPane.inset.leading)
                if !pieces.isEmpty { MadeWall(pieces: pieces) }
                else if shelf?.state == .ready, shelf?.incomplete == nil {
                    NativeEmptyState(title: "Nothing made yet", detail: "When I make something, it shows up here.", inset: WorkPane.inset.leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .modifier(FaceObservation(demand: .key(.makeShelf), reported: $observed))
    }

    private func choose(_ reference: String?) {
        if hudPane == .work { HUDController.shared.work = .make(ref: reference) }
        else { WorkPaneState.shared.tab = .make(ref: reference) }
    }
}

struct PageMakePreview: View {
    let reference: String
    let version: String
    var spot: FaceSourceSpot?
    @Environment(AppModel.self) private var appModel
    @Environment(MadeStage.self) private var stage: MadeStage?
    @State private var observed: String?
    @State private var sheet: String?
    private var key: FaceKey { .makePreview(reference: reference, version: version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }
    private var isSheet: Bool {
        preview?.type.flatMap(SheetTable.delimiter(type:)) != nil
    }

    var body: some View {
        Group {
            if sheet == reference || isSheet {
                PageMakeSheet(reference: reference, version: version, report: { words in if let spot { FaceSourcePages.note(spot.seen, words) } }).id(reference)
            }
            else if let preview, preview.state == .ready, preview.reference == reference, preview.version == version {
                if preview.isPicture, let stage {
                    GrantedMakePreview(preview: preview, spot: spot).id(preview.revision)
                        .contentShape(Rectangle())
                        .pointerStyle(.link)
                        .onTapGesture { stage.press(reference, version: version) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { stage.press(reference, version: version) }
                } else {
                    GrantedMakePreview(preview: preview, spot: spot).id(preview.revision).frame(minHeight: preview.isPicture ? nil : 440)
                }
            } else { MakeReadStatus(state: preview?.state, reading: "Reading the preview…", observed: observed) }
        }
        .onChange(of: isSheet, initial: true) { _, now in if now { sheet = reference } }
        .modifier(FaceObservation(demand: .key(key), reported: $observed))
        .onDisappear { MakePieceWords.shared.said[reference] = nil }
    }
}

struct MakeReadStatus: View {
    let state: FaceReadState?
    var reading = "Reading…"
    var observed: String? = nil

    var body: some View {
        if let observed {
            Text(observed).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
        } else {
            switch state {
            case .ready: EmptyView()
            case .unavailable: FaceReadStatus(state: state)
            case .waiting(let on): ShellLoadingState(text: "Waiting on " + on + "…")
            case nil: ShellLoadingState(text: reading)
            }
        }
    }
}

struct GrantedMakePreview: View {
    let preview: MakePreviewFace
    var spot: FaceSourceSpot?
    var holding: SpotHolding?
    var report: @MainActor (String?) -> Void = { _ in }
    @Environment(\.quietCaptureSession) private var capture
    @State private var tries = 0
    @State private var resources: [FaceResourceAccess.Opened] = []
    @State private var image: NSImage?
    @State private var issue: String?
    private struct Reading: Equatable {
        let preview: MakePreviewFace
        let tries: Int
    }

    private var isBoard: Bool { preview.type.map(BoardDocument.isBoard(type:)) == true }

    var body: some View {
        Group {
            if preview.type == BoardDocument.viewType {
                MadeView(version: preview.version, page: preview.page, report: hear)
            } else if isBoard {
                PageMakeBoard(reference: preview.reference, version: preview.version, report: hear)
            } else if preview.type == Reel.type {
                PageMakeReel(reference: preview.reference, version: preview.version, holding: holding, report: hear)
            } else if let capture {
                let held = capture.held(preview)
                if let image = held?.image { Image(nsImage: image).resizable().scaledToFit().padding(NativeAgentSpacing.md) }
                else if preview.kind == "web", let file = held?.resources.first?.url,
                        let folder = held?.resources.dropFirst().first?.url {
                    MakeMockupView(file: file, folder: folder)
                } else { MakeReadStatus(state: preview.state, reading: "Reading the preview…") }
            } else if let issue { MakeUndrawn(words: issue) { tries += 1 } }
            else if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(NativeAgentSpacing.md)
            } else if let file = resources.first?.url {
                if preview.kind == "web", let folder = resources.dropFirst().first?.url {
                    if let spot {
                        FaceSourceHeld(spot: spot, make: { MakeMockup(file, folder: folder) }) { MakeMockupStand(mockup: $0, spot: spot) }
                    } else { MakeMockupView(file: file, folder: folder, report: hear) }
                } else if ThingShape.runs(type: file.pathExtension) {
                    MovieStage(url: file, plays: false, holding: holding, ready: { report(nil) })
                } else { ThingQuickLook(url: file, plays: false, ready: { report(nil) }) }
            } else { ShellLoadingState(text: "Opening the preview…") }
        }
        .onChange(of: issue) { _, now in if let spot { FaceSourcePages.note(spot.seen, now) } }
        .task(id: Reading(preview: preview, tries: tries)) {
            guard capture == nil, !isBoard, preview.type != BoardDocument.viewType, preview.type != Reel.type else { return }
            for resource in resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }
            resources = []
            image = nil
            issue = nil
            do {
                var opened: [FaceResourceAccess.Opened] = []
                do {
                    guard !preview.resources.isEmpty, preview.kind != "web" || preview.resources.count > 1 else {
                        throw PartCallError(code: "preview_not_shared", message: "I did not share this piece's file with the window, so I can't show it.")
                    }
                    for grant in preview.resources { opened.append(try await FaceResourceAccess.resolve(grant)) }
                    if preview.isPicture, let file = opened.first {
                        guard let decoded = NSImage(data: try await FaceResourceAccess.bytes(file.url)) else {
                            throw PartCallError(code: "image_decode_failed", message: "I couldn't decode this image.")
                        }
                        image = decoded
                    }
                    try Task.checkCancellation()
                    resources = opened
                } catch {
                    for resource in opened where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }
                    throw error
                }
                if image != nil { report(nil) }
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                hear(error.localizedDescription)
            }
        }
        .onDisappear { for resource in resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }; resources = [] }
    }

    private func hear(_ words: String?) {
        issue = words
        report(words)
    }
}

struct MakeUndrawn: View {
    let words: String
    let again: () -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(words).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            Button("Try again", action: again).buttonStyle(.shellPlain)
        }
        .font(ShellType.label)
    }
}

private struct MakeMockupStand: View {
    let mockup: MakeMockup
    let spot: FaceSourceSpot

    var body: some View {
        ZStack {
            FaceSourceStand(thing: mockup, spot: spot).opacity(mockup.failure == nil ? 1 : 0)
            if let failure = mockup.failure { MakeUndrawn(words: failure) { mockup.again() } }
        }
    }
}

enum FaceResourceAccess {
    struct Opened: Sendable { let url: URL; let scoped: Bool }
    @concurrent static func bookmark(_ url: URL) async throws -> Data {
        try url.bookmarkData()
    }
    @concurrent static func resolve(_ grant: ResourceGrant) async throws -> Opened {
        let url: URL
        do { url = try grant.resolveURL() }
        catch ResourceGrant.ResolutionError.stale {
            throw PartCallError(code: "resource_grant_unavailable", message: "I couldn't open the file I shared: " + grant.name)
        }
        return Opened(url: url, scoped: url.startAccessingSecurityScopedResource())
    }
    @concurrent static func bytes(_ url: URL) async throws -> Data { try Data(contentsOf: url) }
}

@MainActor @Observable final class MakeMockup: FaceSourceThing {
    private let web: WKWebView
    private let preview = MakeMockupView.SandboxedPreview()
    private let typing = FaceSourceTyping()
    private let scoped: [URL]
    private(set) var failure: String?

    var view: NSView { web }
    var inUse: Bool { typing.typed }

    init(_ file: URL, folder: URL) {
        scoped = [file, folder].filter { $0.startAccessingSecurityScopedResource() }
        web = MakeMockupView.web(for: preview)
        typing.listen(in: web.configuration.userContentController)
        preview.stopped = { [weak self] in self.map { FaceSourcePages.stopped($0) } ?? false }
        preview.report = { [weak self] in self?.failure = $0 }
        preview.show(file, folder: folder, in: web)
    }

    func again() {
        failure = nil
        preview.again(in: web)
    }

    func show(_ shown: Bool) {}

    func end() {
        MakeMockupView.end(web, preview)
        for url in scoped { url.stopAccessingSecurityScopedResource() }
    }
}

struct MakeMockupView: NSViewRepresentable {
    let file: URL
    let folder: URL
    var report: @MainActor (String?) -> Void = { _ in }
    @Environment(\.quietCaptureSession) private var capture

    func makeCoordinator() -> SandboxedPreview { SandboxedPreview() }

    static func web(for preview: SandboxedPreview) -> WKWebView {
        let view = OfflinePage.view()
        view.navigationDelegate = preview
        return view
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = Self.web(for: context.coordinator)
        context.coordinator.report = report
        if let capture {
            context.coordinator.capture = capture.register(view, cancel: { [weak coordinator = context.coordinator] in coordinator?.cancel() })
        }
        context.coordinator.show(file, folder: folder, in: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.report = report
        context.coordinator.show(file, folder: folder, in: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: SandboxedPreview) { end(view, coordinator) }

    static func end(_ view: WKWebView, _ preview: SandboxedPreview) {
        preview.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class SandboxedPreview: NSObject, WKNavigationDelegate {
        var capture: QuietWebCapture?
        var stopped: (() -> Bool)?
        var report: (@MainActor (String?) -> Void)?
        private var finished = false
        private var shown: (URL, URL)?
        private var folder: URL?
        private var preparation: Task<Void, Never>?

        func cancel() {
            preparation?.cancel()
            preparation = nil
            folder = nil
            report = nil
            capture?.close()
        }

        func again(in view: WKWebView) {
            guard let (file, folder) = shown else { return }
            shown = nil
            show(file, folder: folder, in: view)
        }

        func show(_ file: URL, folder: URL, in view: WKWebView) {
            let folder = folder.standardizedFileURL
            guard shown.map({ $0.0 != file || $0.1 != folder }) ?? true else { return }
            shown = (file, folder)
            finished = false
            preparation?.cancel()
            preparation = nil
            self.folder = nil
            view.stopLoading()
            preparation = Task { [weak self, weak view] in
                guard let self, let view, !Task.isCancelled else { return }
                do {
                    self.folder = folder
                    try await OfflinePage.show(file, folder: folder, in: view)
                } catch is CancellationError {
                    capture?.failed(CancellationError())
                } catch {
                    if let capture { capture.failed(error); return }
                    self.report?("I couldn't prepare this page's offline preview: " + error.localizedDescription)
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard OfflinePage.holds(action.request.url, in: folder) else {
                if action.targetFrame?.isMainFrame == true {
                    capture?.failed(QuietCaptureSession.failure("The Make preview requested navigation outside its granted folder."))
                    if !finished { report?("This page didn't load: it sends itself somewhere else, and nothing outside its own folder opens here.") }
                }
                return .cancel
            }
            return .allow
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            capture?.navigationFinished()
            finished = true
            report?(nil)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }
        private func failed(_ error: any Error) {
            capture?.failed(error)
            let failure = error as NSError
            guard !finished, (failure.domain, failure.code) != (NSURLErrorDomain, NSURLErrorCancelled),
                  (failure.domain, failure.code) != ("WebKitErrorDomain", 102) else { return }
            report?("This page didn't load: " + error.localizedDescription)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if stopped?() != true { report?("This page stopped: its drawing process ended.") }
            capture?.failed(QuietCaptureSession.failure("The Make preview's WebKit process terminated."))
        }
    }
}
