import AppKit
import Foundation
import Quartz
import SwiftUI
import UniformTypeIdentifiers
import NativeAgentShared

// Blueprint: | `ThingOpening.swift` | Every thing the window shows opens: click to look (the Look tab in Advanced, the Work pane in the HUD, in place of the conversation in Simple, with Close), bound to the conversation whose transcript drew it, as that renderer says, and opened in its own app instead when no window shows that conversation's look (a detached conversation that is not the open one), double-click to its own app, right-click, drag out |

extension View {
    func opensThing(_ thing: FaceResolvedAttachment) -> some View { modifier(OpensThing(thing: thing)) }
}

extension EnvironmentValues {
    @Entry var transcriptSession: String? = nil
}

private struct OpensThing: ViewModifier {
    let thing: FaceResolvedAttachment
    @Environment(AppModel.self) private var appModel
    @Environment(\.transcriptSession) private var session
    @Environment(\.layoutProfile) private var layoutProfile
    @State private var issue: String?

    private var look: ThingOpening.Act {
        let simple = layoutProfile == SimpleViewMode.simple
        let shown = session == appModel.activeChatSessionId || simple && session?.hasPrefix("contact:") == true
        return .look(session, shown: shown, simple: simple)
    }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            content
                .contentShape(Rectangle())
                .pointerStyle(.link)
                .onTapGesture(count: 2) { act(.app) }
                .onTapGesture { act(look) }
                .contextMenu {
                    Button("Look") { act(look) }
                    Button("Open") { act(.app) }
                    Button("Show in Finder") { act(.finder) }
                    Divider()
                    Button("Copy") { act(.copy) }
                }
                .onDrag { ThingOpening.dragProvider(thing) { issue = $0 } }
                .help("Click to look; double-click to open")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { act(look) }
                .accessibilityAction(named: "Open") { act(.app) }
                .accessibilityAction(named: "Show in Finder") { act(.finder) }
            if let issue {
                Text(issue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
        }
    }

    private func act(_ act: ThingOpening.Act) {
        issue = nil
        Task { @MainActor in
            do { try await ThingOpening.perform(act, thing) }
            catch { issue = error.localizedDescription }
        }
    }
}

@MainActor
enum ThingOpening {
    enum Act { case look(String?, shown: Bool, simple: Bool), app, finder, copy }

    static func perform(_ act: Act, _ thing: FaceResolvedAttachment) async throws {
        switch act {
        case .look(let session, let shown, let simple):
            let hud = HUDController.shared.isOn
            guard let session, shown else { return try await perform(.app, thing) }
            WorkPaneState.shared.userLook(thing, in: session, inPlace: simple && !hud)
            if hud { HUDController.shared.showWork(.look(id: thing.id)) }
            else if !simple { WorkPaneState.shared.userShow(.look(id: thing.id)) }
        case .app: NSWorkspace.shared.open(try await url(thing))
        case .finder: NSWorkspace.shared.activateFileViewerSelecting([try await url(thing)])
        case .copy:
            let board = NSPasteboard.general
            board.clearContents()
            var objects: [NSPasteboardWriting] = []
            if let image = previewImage(thing) { objects.append(image) }
            if thing.resource != nil { objects.append(try await url(thing) as NSURL) }
            guard !objects.isEmpty, board.writeObjects(objects) else {
                throw PartCallError(code: "clipboard_unavailable", message: "The Mac clipboard did not accept this.")
            }
        }
    }

    static func url(_ thing: FaceResolvedAttachment) async throws -> URL {
        if let resource = thing.resource { return try await TranscriptResource.url(resource) }
        if let failure = thing.failure { throw failure }
        return try previewFile(thing)
    }

    static func previewImage(_ thing: FaceResolvedAttachment) -> NSImage? {
        thing.preview?.png.flatMap(NSImage.init(data:))
    }

    static func dragProvider(_ thing: FaceResolvedAttachment, report: (String?) -> Void) -> NSItemProvider {
        report(nil)
        do {
            if let resource = thing.resource {
                let url = try TranscriptResource.checkedURL(resource)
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

    private static func previewFile(_ thing: FaceResolvedAttachment) throws -> URL {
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
    let thing: FaceResolvedAttachment?
    var close: (() -> Void)? = nil
    @State private var url: URL?
    @State private var issue: String?
    @State private var dragIssue: String?

    var body: some View {
        if let thing {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text(thing.title)
                        .font(ShellType.labelMedium)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Show in Finder") { act(.finder, thing) }
                    Button("Open") { act(.app, thing) }
                        .help("Open in its app")
                    if let close { Button("Close", action: close) }
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .padding(.horizontal, NativeAgentShellLayout.roomGutter)

                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    if let url {
                        ThingQuickLook(url: url)
                    } else if let image = ThingOpening.previewImage(thing) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if issue == nil {
                        ShellLoadingState(text: "Opening the preview…")
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                            .frame(maxHeight: .infinity)
                    }
                    if let issue {
                        Text(issue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrag { ThingOpening.dragProvider(thing) { dragIssue = $0 } }
                if let dragIssue, dragIssue != issue {
                    Text(dragIssue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
                        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                }
            }
            .padding(.bottom, NativeAgentShellLayout.roomGutter)
            .task(id: thing.id) {
                url = nil
                issue = nil
                dragIssue = nil
                do { url = try await ThingOpening.url(thing) }
                catch { issue = error.localizedDescription }
            }
        } else {
            NativeEmptyState(title: "Nothing open to look at", detail: "Click a picture or file in our chat and I'll show it here.")
        }
    }

    private func act(_ act: ThingOpening.Act, _ thing: FaceResolvedAttachment) {
        issue = nil
        Task { @MainActor in
            do { try await ThingOpening.perform(act, thing) }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct ThingQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
