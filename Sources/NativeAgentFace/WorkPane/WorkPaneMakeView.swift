import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
import WebKit
import QuickLookUI
import UniformTypeIdentifiers
// Blueprint: | `WorkPaneMakeView.swift` | Shared Make page, retained version-bound actions, granted native leaves, checked exports and the Make read status |

extension MakePreviewFace {
    var isPicture: Bool {
        kind == "image" || resources.first.map { ($0.name as NSString).pathExtension.lowercased() == "svg" } == true
    }
}

struct WorkPaneMakeView: View {
    let ref: String?
    @Environment(AppModel.self) private var appModel
    @State private var observed: String?
    private var reference: String? { ref ?? shelf?.newest }
    private var selectedVersion: String? {
        get { reference.flatMap { WorkPaneState.shared.selectedMakeVersions[$0] } }
        nonmutating set {
            if let reference { WorkPaneState.shared.selectedMakeVersions[reference] = newValue }
        }
    }
    private var shelf: MakeShelfFace? { appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self) }
    private var readState: FaceReadState? {
        if let ref, let issue = shelf?.incomplete?[ref] { return .unavailable(issue) }
        return shelf?.state
    }
    private var versions: [FaceMakeVersion] {
        guard let shelf else { return [] }
        let reference = ref ?? shelf.newest
        return shelf.versions.filter { $0.reference == reference }
    }
    private var version: FaceMakeVersion? {
        if let selectedVersion { return versions.first { $0.version == selectedVersion } }
        return versions.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Group {
                MakeReadStatus(state: readState, reading: "Reading my Make shelf…", observed: observed)
                if ref == nil, let shelf, shelf.newest != nil, let incomplete = shelf.incomplete {
                    ForEach(incomplete.keys.sorted(), id: \.self) { ref in
                        if let issue = incomplete[ref] { FaceReadStatus(state: .unavailable(issue)) }
                    }
                }
            }
            .padding(.horizontal, WorkPane.inset.leading)
            if let version {
                MakeVersionPage(version: version, versions: versions,
                    selectedVersion: Binding(get: { selectedVersion }, set: { selectedVersion = $0 }),
                    session: appModel.pageSessions.page("work-make/" + version.reference + "/" + version.version))
                    .id(version.kind == BoardDocument.type ? version.reference : version.reference + "/" + version.version)
            } else if let shelf, readState == .ready {
                if ref == nil && shelf.versions.isEmpty {
                    NativeEmptyState(title: "Nothing made yet", detail: "When I make something, it shows up here.", inset: WorkPane.inset.leading)
                } else {
                    NativeEmptyState(title: "I can't find that", detail: "The piece or version you picked isn't on my Make shelf.", inset: WorkPane.inset.leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: versions) {
            if shelf?.state == .ready, let selectedVersion, !versions.contains(where: { $0.version == selectedVersion }) {
                self.selectedVersion = nil
            }
        }
        .onChange(of: reference) { left, _ in if let left { MakePieceWords.shared.said[left] = nil } }
        .onDisappear { if let reference { MakePieceWords.shared.said[reference] = nil } }
        .modifier(FaceObservation(demand: .key(.makeShelf), reported: $observed))
    }
}

private struct MakeVersionPage: View {
    let version: FaceMakeVersion
    let versions: [FaceMakeVersion]
    @Binding var selectedVersion: String?
    let session: FacePageSession
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var observed: String?
    private var key: FaceKey { .makePreview(reference: version.reference, version: version.version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }
    private var titleSnapshot: PartFaceSnapshot? {
        guard let key = preview?.titleKey else { return nil }
        return appModel.face.slot(key).value(as: PartFaceSnapshot.self)
    }
    private var title: String {
        guard preview?.titleKey != nil else { return version.title }
        guard let title = titleSnapshot?.face?.sections.flatMap(\.rows).first?.title else { return "Waiting on the preview title…" }
        return title
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                MakeReadStatus(state: preview?.state, reading: "Reading this version…", observed: observed)
                if let error = titleSnapshot?.error {
                    Text(error.message).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                }
                FaceView(face: WorkPaneFace.make(version, versions: versions, title: title, preview: preview),
                         door: door, session: session, leaf: { block in
                    if let preview, block.key == "make-preview", block.ref == preview.reference, block.revision == preview.revision {
                        return AnyView(GrantedMakePreview(preview: preview).id(preview.revision).frame(minHeight: preview.isPicture ? nil : 240))
                    }
                    return AnyView(Text("This preview doesn't match the file I shared for it, so I'm not showing it.")
                        .font(ShellType.label).foregroundStyle(NativeAgentShell.trouble))
                })
                if version.kind == BoardDocument.type { PageMakeBoard(reference: version.reference, version: version.version) }
            }
            .padding(WorkPane.inset)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
        .modifier(FaceObservation(demand: .key(key), reported: $observed))
    }

    private var door: ClosureFaceDoor {
        let version = version
        return ClosureFaceDoor(open: { _ in }, waitingOn: "Make") { submission in
            guard !submission.checking else {
                return .interrupted(WireFailure(code: "make_outcome_unconfirmed",
                    message: "I can't check from here whether that finished. Check the export destination before making another copy. This check runs no write.",
                    cause: "I have no way to read this request back in Make.", effects: .unknown))
            }
            do {
                switch submission.expectedCall.action {
                case "selectMakeVersion":
                    guard let value = submission.value, versions.contains(where: { $0.version == value }) else {
                        throw WireFailure(code: "make_version_missing", message: "That version isn't on my Make shelf.",
                                          cause: nil, effects: .none)
                    }
                    selectedVersion = value
                    return .init(effects: .none, accepted: true)
                case "exportMake":
                    return try await export(version)
                case "make_again":
                    let reply = try await appModel.client.act(.deskCommand(.init(command: "make_again",
                        handle: version.reference, arguments: ["version": .string(version.version)])))
                    return .init(words: try FaceWindowReply.message(reply), effects: .known, accepted: true)
                case "makeVariations":
                    let acceptance = await appModel.startActiveChatTurn(
                        "Variations of Make " + version.reference + " v" + version.version + " (make.read has its prompt)")
                    if case .rejected(let message) = acceptance {
                        throw WireFailure(code: "make_variations_refused", message: message, cause: nil, effects: .none)
                    }
                    return .init(effects: .known, accepted: true)
                default:
                    throw WireFailure(code: "make_action_unavailable", message: "I can't do that from this Make page.",
                                      cause: nil, effects: .none)
                }
            } catch { return .interrupted(error) }
        }
    }

    private func export(_ version: FaceMakeVersion) async throws -> FaceActOutcome {
        let planned = try await appModel.client.act(.exportMake(.init(reference: version.reference,
            version: version.version, destination: .project(session: appModel.activeChatSessionId))))
        guard case .makeExportChoice(let choice) = planned else {
            _ = try FaceWindowReply.committed(planned)
            return .init(words: try FaceWindowReply.message(planned), effects: .known, accepted: true)
        }
        let directory: FaceResourceAccess.Opened?
        if let grant = choice.directory { directory = try await FaceResourceAccess.resolve(grant) }
        else { directory = nil }
        defer { if let directory, directory.scoped { directory.url.stopAccessingSecurityScopedResource() } }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = choice.name
        panel.directoryURL = directory?.url
        if let type = UTType(filenameExtension: (choice.name as NSString).pathExtension) { panel.allowedContentTypes = [type] }
        guard try await FaceNativePanel.choose(panel) == .OK, let url = panel.url else {
            return .init(words: "Export cancelled.", effects: .none, accepted: true)
        }
        let folder = url.deletingLastPathComponent()
        let bookmark = try await FaceResourceAccess.bookmark(folder)
        let grant = ResourceGrant(id: UUID(), name: folder.lastPathComponent, bookmark: bookmark, writable: true)
        let reply = try await appModel.client.act(.exportMake(.init(reference: version.reference, version: version.version,
            destination: .chosen(directory: grant, name: url.lastPathComponent))))
        _ = try FaceWindowReply.committed(reply)
        return .init(words: try FaceWindowReply.message(reply), effects: .known, accepted: true)
    }
}

struct PageMakePreview: View {
    let reference: String
    let version: String
    @Environment(AppModel.self) private var appModel
    @State private var observed: String?
    private var key: FaceKey { .makePreview(reference: reference, version: version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }

    var body: some View {
        Group {
            if let preview, preview.state == .ready, preview.reference == reference, preview.version == version {
                let table = preview.resources.first.map { SheetTable.delimiter(type: ($0.name as NSString).pathExtension) != nil } == true
                GrantedMakePreview(preview: preview).id(preview.revision).frame(minHeight: table || preview.isPicture ? nil : 440)
            } else { MakeReadStatus(state: preview?.state, reading: "Reading the preview…", observed: observed) }
        }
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

private struct GrantedMakePreview: View {
    let preview: MakePreviewFace
    @Environment(\.quietCaptureSession) private var capture
    @State private var resources: [FaceResourceAccess.Opened] = []
    @State private var image: NSImage?
    @State private var issue: String?
    var body: some View {
        Group {
            if preview.resources.first.map({ BoardDocument.isBoard(type: ($0.name as NSString).pathExtension) }) == true {
                PageMakeBoard(reference: preview.reference, version: preview.version)
            } else if let capture {
                let held = capture.held(preview)
                if let image = held?.image { Image(nsImage: image).resizable().scaledToFit().padding(NativeAgentSpacing.md) }
                else if let table = held?.table, let file = held?.resources.first?.url,
                        let delimiter = SheetTable.delimiter(type: file.pathExtension) {
                    MakeSheetView(file: file, delimiter: delimiter, reference: preview.reference, version: preview.version, read: table)
                } else if preview.kind == "web", let file = held?.resources.first?.url,
                        let folder = held?.resources.dropFirst().first?.url {
                    MakeMockupView(file: file, folder: folder)
                } else { MakeReadStatus(state: preview.state, reading: "Reading the preview…") }
            } else if let issue { Text(issue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            else if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(NativeAgentSpacing.md)
            } else if let file = resources.first?.url {
                if preview.kind == "web", let folder = resources.dropFirst().first?.url {
                    MakeMockupView(file: file, folder: folder)
                } else if preview.kind == "web" {
                    Text("I did not share this mockup's resource folder with the window, so I can't show it.")
                        .font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
                } else if let delimiter = SheetTable.delimiter(type: file.pathExtension) {
                    MakeSheetView(file: file, delimiter: delimiter, reference: preview.reference, version: preview.version)
                } else { MakeQuickLookView(file: file) }
            } else if preview.resources.isEmpty {
                Text("I did not share this preview's file with the window, so I can't show it.")
                    .font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
            } else { ShellLoadingState(text: "Opening the preview…") }
        }
        .task(id: preview) {
            guard capture == nil, preview.resources.first.map({ BoardDocument.isBoard(type: ($0.name as NSString).pathExtension) }) != true
            else { return }
            for resource in resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }
            resources = []
            image = nil
            issue = nil
            do {
                var opened: [FaceResourceAccess.Opened] = []
                do {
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
            } catch { issue = error.localizedDescription }
        }
        .onDisappear { for resource in resources where resource.scoped { resource.url.stopAccessingSecurityScopedResource() }; resources = [] }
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

struct MakeMockupView: NSViewRepresentable {
    let file: URL
    let folder: URL
    @Environment(\.quietCaptureSession) private var capture

    func makeCoordinator() -> SandboxedPreview { SandboxedPreview() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        if let capture {
            context.coordinator.capture = capture.register(view, cancel: { [weak coordinator = context.coordinator] in coordinator?.cancel() })
        }
        context.coordinator.show(file, folder: folder, in: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.show(file, folder: folder, in: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: SandboxedPreview) {
        coordinator.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class SandboxedPreview: NSObject, WKNavigationDelegate {
        var capture: QuietWebCapture?
        private var shown: (URL, URL)?
        private var folder: URL?
        private var guarded = false
        private var preparation: Task<Void, Never>?

        private static let rules = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}]
        """
        private static var compiled: WKContentRuleList?

        func cancel() {
            preparation?.cancel()
            preparation = nil
            folder = nil
            capture?.close()
        }

        func show(_ file: URL, folder: URL, in view: WKWebView) {
            let folder = folder.standardizedFileURL
            guard shown.map({ $0.0 != file || $0.1 != folder }) ?? true else { return }
            shown = (file, folder)
            preparation?.cancel()
            preparation = nil
            self.folder = nil
            view.stopLoading()
            preparation = Task { [weak self, weak view] in
                guard let self, let view, !Task.isCancelled else { return }
                do {
                    let rules: WKContentRuleList
                    if let compiled = Self.compiled { rules = compiled }
                    else {
                        guard let compiled = try await WKContentRuleListStore.default()
                            .compileContentRuleList(forIdentifier: "NativeAgentMakeOffline", encodedContentRuleList: Self.rules) else {
                            throw PartCallError(code: "offline_rules_missing", message: "My offline guard for this preview didn't compile.")
                        }
                        Self.compiled = compiled
                        rules = compiled
                    }
                    try Task.checkCancellation()
                    if !self.guarded {
                        view.configuration.userContentController.add(rules)
                        self.guarded = true
                    }
                    self.folder = folder
                    view.loadFileURL(file, allowingReadAccessTo: folder)
                } catch is CancellationError {
                    capture?.failed(CancellationError())
                } catch {
                    if let capture { capture.failed(error); return }
                    let reason = error.localizedDescription
                        .replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;")
                        .replacingOccurrences(of: ">", with: "&gt;")
                    view.loadHTMLString("<p>I couldn't prepare the offline preview: " + reason + "</p>", baseURL: nil)
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if let url, ["about", "data", "blob"].contains(url.scheme ?? "") { return .allow }
            guard let url, url.isFileURL, let folder,
                  url.standardizedFileURL.pathComponents.starts(with: folder.pathComponents) else {
                if action.targetFrame?.isMainFrame == true {
                    capture?.failed(QuietCaptureSession.failure("The Make preview requested navigation outside its granted folder."))
                }
                return .cancel
            }
            return .allow
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { capture?.navigationFinished() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { capture?.failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            capture?.failed(error)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            capture?.failed(QuietCaptureSession.failure("The Make preview's WebKit process terminated."))
        }
    }
}

struct MakeQuickLookView: NSViewRepresentable {
    let file: URL

    final class QuickLookSelection { var shown: URL? }

    func makeCoordinator() -> QuickLookSelection { QuickLookSelection() }

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else {
            return NSHostingView(rootView: Text("I can't show this file with Quick Look.").font(ShellType.label)
                .foregroundStyle(ShellInk.quiet))
        }
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? QLPreviewView else { return }
        guard context.coordinator.shown != file else { return }
        context.coordinator.shown = file
        view.previewItem = file as NSURL
    }
}
