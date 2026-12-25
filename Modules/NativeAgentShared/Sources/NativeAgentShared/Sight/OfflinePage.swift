import Foundation
import WebKit
// Blueprint: | `OfflinePage.swift` | `OfflinePage`: the one rule every made page is drawn by, on the Mac and the phone: its own scripts off, a store of its own that keeps nothing, everything but the file, its folder and what is written in it blocked before it is loaded, and a page whose rule can't be set never loaded |

@MainActor
public enum OfflinePage {
    private static let rules = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}]
    """
    private static var compiled: WKContentRuleList?

    public static func view(_ frame: CGRect = .zero) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
#if os(iOS)
        configuration.allowsInlineMediaPlayback = true
#endif
        return WKWebView(frame: frame, configuration: configuration)
    }

    public static func show(_ file: URL, folder: URL, in view: WKWebView) async throws {
        if compiled == nil {
            compiled = try await WKContentRuleListStore.default()
                .compileContentRuleList(forIdentifier: "NativeAgentMakeOffline", encodedContentRuleList: rules)
        }
        guard let compiled else { throw PartCallError(code: "offline_rules_missing", message: "My offline guard for this page didn't compile.") }
        try Task.checkCancellation()
        view.configuration.userContentController.removeAllContentRuleLists()
        view.configuration.userContentController.add(compiled)
        view.loadFileURL(file, allowingReadAccessTo: folder)
    }

    public static func holds(_ url: URL?, in folder: URL?) -> Bool {
        guard let url else { return false }
        if ["about", "data", "blob"].contains(url.scheme ?? "") { return true }
        guard url.isFileURL, let folder else { return false }
        return url.standardizedFileURL.pathComponents.starts(with: folder.standardizedFileURL.pathComponents)
    }
}
