import AppKit
import NativeAgentShared
import SwiftUI
import WebKit
// Blueprint: | `FaceSourceView+Web.swift` | A view's live page: one web view per view block the user scrolls and clicks, JavaScript on, its own non-persistent store (no cookies of the user's or the app's, not the built-in browser's session), only http(s) followed (new windows, downloads, file: and every other scheme refused, no camera, microphone, file picker or dialogs), media only on the user's gesture and suspended (once, and released once) while it is not seen; a first load that answers with a picture or a movie shown as one, a first load the page refuses or that fails said in place, a superseded navigation's answer ignored; and `FaceSourcePages`, the failure each view of a pane noted as it loads or plays and what each held page shows now (from one snapshot of its address, title and the text in its viewport, or why not: not seen, failed) with the address it was admitted for, for the agent's pane.read |

struct FaceSourceWeb: View {
    let seen: PartFace.Seen
    let view: PartFace.Viewport
    let place: String
    let shown: Bool
    @State private var failure: String?
    @State private var served: String?

    private var media: PartFace.Seen {
        var media = seen
        media.medium = served ?? seen.medium
        return media
    }

    var body: some View {
        if served == "still" {
            FaceSourceStill(seen: media, cover: view.fit == "cover", shown: shown)
        } else if served == "motion" {
            FaceSourceMovie(seen: media, view: view, shown: shown)
        } else if let address = seen.url, let url = URL(string: address) {
            ZStack {
                FaceSourceWebView(place: place, url: url, shown: shown, failure: $failure, served: $served)
                if let failure { FaceSourceState(title: url.host ?? address, detail: failure) }
            }
        } else {
            FaceSourceState(title: "Page", detail: "I was given no address to open.")
        }
    }
}

private struct FaceSourceWebView: NSViewRepresentable {
    let place: String
    let url: URL
    let shown: Bool
    @Binding var failure: String?
    @Binding var served: String?

    func makeCoordinator() -> FaceSourcePages.Page { FaceSourcePages.Page() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.view = view
        tie(context.coordinator)
        context.coordinator.open(url)
        context.coordinator.show(shown)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        tie(context.coordinator)
        if context.coordinator.source != url { context.coordinator.open(url) }
        context.coordinator.show(shown)
    }

    private func tie(_ page: FaceSourcePages.Page) {
        page.report = { failure = $0 }
        page.serve = { served = $0 }
        FaceSourcePages.hold(page, at: place)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: FaceSourcePages.Page) {
        coordinator.show(false)
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        coordinator.view = nil
    }
}

@MainActor enum FaceSourcePages {
    private static var held: [String: Held] = [:]
    private static var faults: [String: PaneViewSight] = [:]
    private static let snapshot = """
        const root = document.body || document.documentElement;
        const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const seen = [];
        let size = 0, node;
        while ((node = walk.nextNode()) && size < 24576) {
            const text = node.nodeValue.trim();
            if (!text) continue;
            const range = document.createRange();
            range.selectNodeContents(node);
            const box = range.getBoundingClientRect();
            if (box.width > 0 && box.bottom > 0 && box.right > 0 && box.top < innerHeight && box.left < innerWidth) {
                seen.push(text);
                size += text.length;
            }
        }
        return {url: location.href, title: document.title, text: seen.join("\\n")};
        """

    private final class Held {
        weak var page: Page?
        init(_ page: Page) { self.page = page }
    }

    static func hold(_ page: Page, at place: String) {
        guard held[place]?.page !== page else { return }
        held = held.filter { $0.value.page != nil }
        held[place] = Held(page)
    }

    static func note(_ seen: PartFace.Seen, _ failure: String?) {
        guard let place = seen.place else { return }
        faults[place] = failure.map { PaneViewSight(key: "", source: seen.url, url: nil, title: nil, text: nil, failure: $0) }
    }

    static func read(_ pane: String) async -> [PaneViewSight] {
        held = held.filter { $0.value.page?.view != nil }
        var sights: [PaneViewSight] = []
        for (place, entry) in held.sorted(by: { $0.key < $1.key }) where place.hasPrefix(pane + "#") {
            guard let page = entry.page, let view = page.view else { continue }
            let key = String(place.dropFirst(pane.count + 1))
            let source = page.source?.absoluteString
            func failed(_ words: String) -> PaneViewSight {
                PaneViewSight(key: key, source: source, url: nil, title: nil, text: nil, failure: words)
            }
            if let failure = page.failure { sights.append(failed(failure)); continue }
            guard page.visible else {
                sights.append(failed("it is not seen now (its pane is covered, scrolled past it or away), so it is not read"))
                continue
            }
            let answer = try? await view.callAsyncJavaScript(snapshot, arguments: [:], in: nil, contentWorld: .defaultClient)
            guard let read = answer as? [String: Any], let text = read["text"] as? String else {
                sights.append(failed("its page could not be read just now"))
                continue
            }
            sights.append(PaneViewSight(key: key, source: source, url: read["url"] as? String, title: read["title"] as? String,
                                        text: String(text.prefix(PaneViewSight.textLimit)), failure: nil))
        }
        for (place, fault) in faults.sorted(by: { $0.key < $1.key }) where place.hasPrefix(pane + "#") && held[place] == nil {
            var sight = fault
            sight.key = String(place.dropFirst(pane.count + 1))
            sights.append(sight)
        }
        return sights
    }

    @MainActor final class Page: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var view: WKWebView?
        private(set) var source: URL?
        private(set) var failure: String?
        private(set) var visible = true
        private var loaded = false
        private var latest: WKNavigation?
        var report: @MainActor (String?) -> Void = { _ in }
        var serve: @MainActor (String) -> Void = { _ in }

        func open(_ url: URL) {
            source = url
            loaded = false
            settle(nil)
            latest = view?.load(URLRequest(url: url))
        }

        func show(_ shown: Bool) {
            guard shown != visible else { return }
            visible = shown
            view?.setAllMediaPlaybackSuspended(!shown)
        }

        private func settle(_ words: String?) {
            guard words != failure else { return }
            failure = words
            let report = report
            Task { @MainActor in report(words) }
        }

        private func refuse(_ main: Bool, _ words: String) {
            if main, !loaded { settle(words) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let main = action.targetFrame?.isMainFrame == true
            guard !action.shouldPerformDownload else { refuse(main, "It is a download, which a pane never takes."); return .cancel }
            let scheme = action.request.url?.scheme?.lowercased() ?? ""
            if ["http", "https"].contains(scheme) { return .allow }
            if !main, action.targetFrame != nil, ["about", "data", "blob"].contains(scheme) { return .allow }
            refuse(main, "It leads to \(scheme.isEmpty ? "an address" : scheme + ":") that a pane never opens.")
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard response.isForMainFrame, !loaded else { return response.canShowMIMEType ? .allow : .cancel }
            let type = response.response.mimeType?.lowercased() ?? ""
            if type.hasPrefix("image/") { serve("still"); return .cancel }
            if type.hasPrefix("video/") { serve("motion"); return .cancel }
            guard response.canShowMIMEType else {
                settle("It answered with \(type.isEmpty ? "content" : type) that a page view does not open.")
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            latest = navigation
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor ([URL]?) -> Void) { completionHandler(nil) }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === latest else { return }
            loaded = true
            settle(nil)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard navigation === latest, !Self.ours(error) else { return }
            settle("It did not load: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard navigation === latest, !Self.ours(error) else { return }
            settle("It stopped loading: \(error.localizedDescription)")
        }

        private static func ours(_ error: Error) -> Bool {
            let error = error as NSError
            return error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { settle("The page stopped running.") }
    }
}
