import Foundation
import NativeAgentShared
import QuickLook
import SwiftUI
import UIKit
import WebKit
// Blueprint: | `MadeFileView.swift` | A real file drawn as itself: a picture and a movie on their own stages, where an area can be held, a page by the shelf's own rule (`OfflinePage`), its links opened outside, one that can't be drawn by it said, words as a document, a board as its drawing, everything else in the system's Quick Look |

struct MadeFileView: View {
    let file: URL
    let title: String
    var holding: SpotHolding?

    var body: some View {
        switch MadeThing.drawing(file) {
        case .picture: MadePictureStage(file: file, title: title, holding: holding).ignoresSafeArea(edges: .bottom)
        case .movie: MadeMovieStage(file: file, holding: holding)
        case .page: MadePage(file: file).ignoresSafeArea(edges: .bottom)
        case .words(let format): MadeWords(file: file, format: format)
        case .board: MadeBoard(file: file)
        case .quickLook: MadeQuickLook(file: file).ignoresSafeArea(edges: .bottom)
        }
    }
}

private struct MadeWords: View {
    let file: URL
    let format: String

    var body: some View {
        List {
            FaceDocumentReader(identity: file, format: format) { _ in
                try await Task.detached(priority: .userInitiated) {
                    var encoding = String.Encoding.utf8
                    return try String(contentsOf: file, usedEncoding: &encoding)
                }.value
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .faceList()
        .phoneFaceStyle()
    }
}

private struct MadeQuickLook: UIViewControllerRepresentable {
    let file: URL

    final class Source: NSObject, QLPreviewControllerDataSource {
        let file: URL
        init(_ file: URL) { self.file = file }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { file as NSURL }
    }

    func makeCoordinator() -> Source { Source(file) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

private struct MadePage: View {
    let file: URL
    @State private var trouble: String?

    var body: some View {
        if let trouble { Text(trouble).font(.footnote).foregroundStyle(AlivePalette.secondary).padding() }
        else { MadePageView(file: file) { trouble = $0 } }
    }
}

private struct MadePageView: UIViewRepresentable {
    let file: URL
    let undrawn: (String) -> Void

    final class Guide: NSObject, WKNavigationDelegate {
        let folder: URL
        var showing: Task<Void, Never>?

        init(_ folder: URL) { self.folder = folder }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if OfflinePage.holds(action.request.url, in: folder) { return .allow }
            if action.navigationType == .linkActivated, let url = action.request.url, ["http", "https", "mailto", "tel"].contains(url.scheme ?? "") {
                await UIApplication.shared.open(url)
            }
            return .cancel
        }
    }

    func makeCoordinator() -> Guide { Guide(file.deletingLastPathComponent()) }

    func makeUIView(context: Context) -> WKWebView {
        let view = OfflinePage.view(), guide = context.coordinator
        view.navigationDelegate = guide
        view.isOpaque = false
        view.backgroundColor = .clear
        guide.showing = Task { [weak view] in
            guard let view else { return }
            do { try await OfflinePage.show(file, folder: guide.folder, in: view) }
            catch is CancellationError {}
            catch { undrawn("This page can\u{2019}t be drawn here: " + error.localizedDescription) }
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Guide) { coordinator.showing?.cancel() }
}
