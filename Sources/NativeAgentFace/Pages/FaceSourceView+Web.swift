import AppKit
import NativeAgentShared
import Observation
import SwiftUI
import WebKit
// Blueprint: | `FaceSourceView+Web.swift` | A view's live page (`FaceSourcePage`, held by `FaceSourcePages`): one web view per view block the user scrolls and clicks, JavaScript on, suspended by WebKit while it is out of the window, its own non-persistent store (no cookies of the user's or the app's, not the built-in browser's session), only http(s) followed (new windows, downloads, file: and every other scheme refused, no camera, microphone, file picker or dialogs), media only on the user's gesture and suspended (once, and released once) while it is not seen; a first load that answers with a picture or a movie shown as one, a first load the page refuses or that fails said in place, a superseded navigation's answer ignored, and one that stops running while out of sight opened again when it is back |

struct FaceSourceWeb: View {
    let spot: FaceSourceSpot
    let view: PartFace.Viewport

    var body: some View {
        if let address = spot.seen.url, let url = URL(string: address) {
            FaceSourceHeld(spot: spot, make: { FaceSourcePage(url) }) { page in
                if let served = page.served {
                    let answered = media(served)
                    if served == "still" { FaceSourceStill(seen: answered, cover: view.fit == "cover", shown: spot.shown) }
                    else { FaceSourceMovie(spot: FaceSourceSpot(seen: answered, page: spot.page, key: spot.key, here: spot.here, shown: spot.shown), view: view) }
                } else {
                    FaceSourceStand(thing: page, spot: spot)
                    if let failure = page.failure { FaceSourceState(title: url.host ?? address, detail: failure) }
                }
            }
        } else {
            FaceSourceState(title: "Page", detail: "I was given no address to open.")
        }
    }

    private func media(_ served: String) -> PartFace.Seen {
        var media = spot.seen
        media.medium = served
        return media
    }
}

@MainActor @Observable
final class FaceSourcePage: NSObject, FaceSourceThing, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored let source: URL
    private(set) var failure: String?
    private(set) var served: String?
    @ObservationIgnored private(set) var shown = true
    @ObservationIgnored private let typing = FaceSourceTyping()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var latest: WKNavigation?

    var view: NSView { web }
    var inUse: Bool { typing.typed }

    init(_ url: URL) {
        source = url
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.inactiveSchedulingPolicy = .suspend
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        typing.listen(in: configuration.userContentController)
        web.allowsLinkPreview = false
        web.navigationDelegate = self
        web.uiDelegate = self
        latest = web.load(URLRequest(url: url))
    }

    func show(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        web.setAllMediaPlaybackSuspended(!shown)
    }

    func end() {
        show(false)
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    private func settle(_ words: String?) {
        if words != failure { failure = words }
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
        if type.hasPrefix("image/") { served = "still"; return .cancel }
        if type.hasPrefix("video/") { served = "motion"; return .cancel }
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { typing.forget() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !FaceSourcePages.stopped(self) { settle("The page stopped running.") }
    }
}
