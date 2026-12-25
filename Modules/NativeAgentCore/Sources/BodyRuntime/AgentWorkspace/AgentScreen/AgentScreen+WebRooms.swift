import Foundation
import PersistenceCore
import MacNerves
// Blueprint: | `AgentScreen+WebRooms.swift` | Render browser rooms and bind tab actions |

extension AgentScreen {
    static func tabName(workspace: WorkspaceOperation, _ tab: Int64, dataRoot: URL, scope: String) -> String {
        do {
            return "tab.\(try withNames(workspace: workspace, dataRoot) { try $0.number("tab:" + scope, id: String(tab)) { [String(tab)] } })"
        } catch { return nameFailure(error) }
    }

    static func tabTitle(_ page: ChromePageMirror.Page) -> String {
        if !page.title.isEmpty { return page.title }
        let bare = page.url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        return bare.isEmpty ? "untitled" : bare
    }

    static func webTabCell(workspace: WorkspaceOperation, dataRoot: URL, scope: String, now: Date) -> String? {
        guard let page = ChromePageMirror.page(tab: nil, dataRoot: dataRoot, session: scope) else { return nil }
        return tabName(workspace: workspace, page.tab, dataRoot: dataRoot, scope: scope) + " \"" + clip(tabTitle(page), 28) + "\" "
            + age(now.timeIntervalSince(page.at))
    }

    static func webTarget(workspace: WorkspaceOperation, _ name: String, verb: String?, dataRoot: URL, scope: String) -> Target? {
        do {
            if name == "browser", verb == "go" {
                return .action(AgentWorkspaceApps.website().action)
            }
            guard name.hasPrefix("tab."), let n = Int(name.dropFirst(4)),
                  let saved = try withNames(workspace: workspace, dataRoot, { $0.id("tab:" + scope, n) }),
                  let tab = Int64(saved) else { return nil }
            let bound: [String: JSONValue] = ["tab_id": .int(tab)]
            switch verb {
            case nil:
                let place = AgentWorkspaceLocation.record(tool: "browser.chrome_snapshot",
                    input: bound.merging(["scope": .string("main_content")]) { a, _ in a }, title: "Browser tab")
                return .action(.open(place))
            case "go": return .action(.perform(tool: "browser.chrome_navigate", input: bound, title: "Go to an address", textField: "url", isEffect: true))
            case "click": return .action(.perform(tool: "browser.chrome_click", input: bound, title: "Click in " + name, textField: "node_id", isEffect: true))
            case "fill": return .action(.perform(tool: "browser.chrome_fill", input: bound, title: "Fill in " + name, textField: "fields", isEffect: true))
            case "more":
                return .action(.perform(tool: "browser.chrome_scroll", input: bound.merging(["delta_x": .int(0), "delta_y": .int(800)]) { a, _ in a },
                                        title: "Scroll " + name, textField: nil, isEffect: true))
            default: return nil
            }
        } catch { return .page(nameFailure(error)) }
    }

    static func tabRoom(workspace: WorkspaceOperation, _ input: [String: JSONValue], dataRoot: URL, scope: String, issue: String?, now: Date) -> String {
        let tab: Int64? = if case .int(let value)? = input["tab_id"] { value } else { nil }
        guard let page = ChromePageMirror.page(tab: tab, dataRoot: dataRoot, session: scope) else {
            return screen(["TAB", "no page read"], [["No page has been read in this tab yet."], issue.map { section("READ", [$0]) } ?? []],
                verbs: [("browser.go", "open a website (text: its address)")], back: "Back: home · browser.")
        }
        let name = tabName(workspace: workspace, page.tab, dataRoot: dataRoot, scope: scope)
        let lines = page.text.split(separator: "\n").map(String.init)
        let rows = lines.filter { $0.range(of: #"^\s*\d+  "#, options: .regularExpression) != nil }
        let cap = 24
        var shown = rows.prefix(cap).map { clip($0, 110) }
        if rows.count > cap { shown.append("+\(rows.count - cap) rows in this snapshot · app {action:\"chrome.snapshot\"} reads a bounded snapshot") }
        if shown.isEmpty { shown = ["no numbered rows in this saved snapshot"] }
        let status = lines.dropFirst().first.map { $0.replacingOccurrences(of: #"^snapshot_id \S+ ?·? ?"#, with: "", options: .regularExpression) } ?? ""
        return screen([name, "Chrome", tabTitle(page), "read " + age(now.timeIntervalSince(page.at)) + " ago"],
            [section("AT", [clip(page.url, 100)] + (status.isEmpty ? [] : [clip(status, 100)])), section("PAGE", shown),
             issue.map { section("READ", [$0]) } ?? []],
            verbs: [(name, "read it again"), (name + ".go", "open another address here (text: url)"),
                    (name + ".click", "click a row (text: its number or label)"),
                    (name + ".fill", "fill and send (text: Email: a@b; Message: hi; submit: Send)"),
                    (name + ".more", "scroll down")],
            back: "Back: home · browser.")
    }

    static func browserRoom(workspace: WorkspaceOperation, dataRoot: URL, scope: String, person: String, now: Date) -> String {
        guard BrowserConnectionMirror.usesChrome else {
            return screen(["BROWSER", BrowserConnectionMirror.home ?? "No Chrome"], [
                section("ON THE MAC", ["mac.look reads the browser actually in use. mac.act works its controls and forms.",
                    "Search in a new tab. Check the page before typing. mac.go opens links in the default browser.",
                    "Compare public pages with web.read. queue.add can watch fields of a read on a schedule."])
            ], verbs: [("mac.look", "read an open window (text: app name)"), ("browser.go", "open in the default browser (text: URL)"),
                       ("research", "look up a subject or read a link")])
        }
        let link = BrowserConnectionMirror.connected == true ? person + "'s Chrome connected" : BrowserConnectionMirror.home ?? "Chrome connection unobserved"
        var verbs: [(String, String)] = [("browser.go", "open a website in my own tab (text: its address)")]
        var tab = ["no page read in this chat · browser.go opens an address"]
        if let page = ChromePageMirror.page(tab: nil, dataRoot: dataRoot, session: scope) {
            let name = tabName(workspace: workspace, page.tab, dataRoot: dataRoot, scope: scope)
            tab = [pad(name, 8) + clip(tabTitle(page), 50) + " · read " + age(now.timeIntervalSince(page.at)) + " ago",
                   pad("", 8) + clip(page.url, 90)]
            verbs.insert((name, "open that page"), at: 0)
        }
        verbs.append(("research", "search the web or read a page"))
        return screen(["BROWSER", link], [section("MY TAB", tab)], verbs: verbs)
    }
}
