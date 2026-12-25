import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+WindowShown.swift` | `MacFourVerbs.windowShown`: what a look says of the window itself above what it shows: the page's title and address, the words selected in it, whether the page changed while it was read or that this is not known, and where the window stands when it is not in view |

extension MacFourVerbs {
    static func windowShown(_ look: MacSightCaptureBinding, app: String?, bundle: String?, pid: Int32?,
                            context: MacOperationContext) -> (words: String, detail: [String: JSONValue]) {
        guard let pid else { return ("", [:]) }
        var lines: [String] = []
        var detail: [String: JSONValue] = [:]
        let page = look.page
        let browser = bundle.map { ActivityPolicy.browserBundleIDs.contains($0) } == true
        if let page, let shown = pageShown(page, now: page.now(in: look.window?.nativeWindow, pid: pid, context: context), browser: browser) {
            lines += shown.lines
            detail["page"] = .object(shown.detail)
        }
        if let window = look.window?.nativeWindow, let standing = MacWindowStanding.read(window, pid: pid, context: context) {
            detail["window_state"] = .string(standing.place.rawValue)
            if let words = standing.place.words(app: app ?? "the app", page: page != nil) { lines.append(words) }
        }
        return (lines.map { $0 + "\n" }.joined(), detail)
    }

    private static func pageShown(_ page: MacWindowPage, now: MacWindowPage.Now?, browser: Bool) -> (lines: [String], detail: [String: JSONValue])? {
        let raw = now?.address ?? page.address
        let web = raw.flatMap(URLComponents.init(string:))?.scheme.map { ["http", "https"].contains($0.lowercased()) } == true
        guard web || browser else { return nil }
        func title(_ text: String?) -> String? {
            text.flatMap { MacScreenPageCompiler.display(MacScreenViewTextRedaction.redactedLegendString($0, valueChars: MacAXLimits.hardValueChars)) }
        }
        func address(_ text: String?) -> String? {
            text.map { MacAccessibilityReader.truncate(ContextSecretContentPolicy.redactedFragment($0), to: 512) }
        }
        let name = title(now?.title ?? page.title), place = address(raw)
        let called = name.map { "\u{201C}" + $0 + "\u{201D}" } ?? "untitled"
        let since = now?.address == nil ? ", its address when the look began" : ""
        var lines = ["Page: " + called + (place.map { " at " + $0 + since } ?? "; its address could not be read") + "."]
        var detail: [String: JSONValue] = ["title": name.map(JSONValue.string) ?? .null, "address": place.map(JSONValue.string) ?? .null]
        let change: (known: Bool?, words: String?)
        if let now {
            let once = (page.address == nil) != (now.address == nil) ? "address" : (page.title == nil) != (now.title == nil) ? "title" : nil
            if let was = page.address, let then = now.address, was != then {
                change = (true, "The page changed while it was being read: it was \(address(was) ?? "elsewhere"). What follows may mix the two; look again.")
            } else if let was = page.title, let then = now.title, was != then {
                change = (true, "Its title changed while it was being read; it was \u{201C}\(title(was) ?? "untitled")\u{201D}.")
            } else if let once {
                change = (nil, "Its \(once) could be read only once during the look, so whether the page changed is not known; look again.")
            } else { change = (page.address == nil ? nil : false, nil) }
        } else {
            change = (nil, "The page went away or stopped answering before it could be read a second time, so what follows may be what was there before; look again.")
        }
        detail["changed"] = change.known.map(JSONValue.bool) ?? .null
        if let words = change.words { lines.append(words) }
        if let words = now?.selected,
           let selected = MacScreenPageCompiler.display(MacScreenViewTextRedaction.redactedLegendString(words, valueChars: 2_000)) {
            lines.append("Selected on the page: \u{201C}" + selected + "\u{201D}")
            detail["selected"] = .string(selected)
        }
        return (lines, detail)
    }
}
