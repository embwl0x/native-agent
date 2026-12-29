import Foundation
import Synchronization
import NativeAgentCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromePress.swift` | `pressChrome`, the one place a page is pressed: under Full Mac it goes; otherwise it goes where the page itself shows that nothing leaves it, and what else it sets off is judged there, asked about with its terms (`PagePress`), and held to them after the yes. A press whose end was not seen shows the page before it goes again |

private struct ChromeUnseenPress {
    private static let state = Mutex<[String: Date]>([:])
    static func note(_ press: String) {
        state.withLock { kept in
            kept[press] = Date()
            if kept.count > 64, let oldest = kept.min(by: { $0.value < $1.value })?.key { kept[oldest] = nil }
        }
    }
    static func take(_ press: String) -> Date? { state.withLock { $0.removeValue(forKey: press) } }
}

extension AppToolExecutor {
    struct ChromePressing {
        let tool: String
        var call: [String: JSONValue]
        let asked: [String: JSONValue]
        let page: ChromePageMirror.Page?
        let row: ChromePageMirror.Row?
        let held: Bool
        var read: String?
        let surface: String
        let turn: Turn

        var onto: ChromePageMirror.Row? {
            guard tool == "browser.chrome_drag", let node = call["target_node_id"]?.stringValue else { return nil }
            return page?.rows.first { $0.node == node }
        }

        func unseen(_ root: URL) -> String? {
            guard let page, let row else { return nil }
            return [root.path, turn.verifiedSessionID ?? "", AppToolExecutor.chromeOrigin(page.url) ?? "", row.role, ChromePageMirror.norm(row.label),
                    call["key"]?.stringValue ?? ""].joined(separator: "\u{0}")
        }
    }

    private static let chromePresses: Set<String> = ["browser.chrome_click", "browser.chrome_double_click", "browser.chrome_keypress", "browser.chrome_drag"]
    static let chromeEffectNotShown = "effect_not_shown"

    func pressChrome(_ pressing: ChromePressing, run: ChromeRun) async throws -> (result: JSONValue, went: Bool) {
        let response = try await attemptChromePress(pressing, run: run)
        if response.went, let page = pressing.page, let result = response.result.objectValue,
           result["consequence"] == .string("navigation_started") || result["documentId"]?.nonemptyString.map({ $0 != page.document }) == true {
            ChromePageMirror.forget(tab: page.tab, snapshotID: page.snapshotID)
        }
        guard response.went, case .object(let result) = response.result, result["outcome"] == .string("refused"),
              Self.chromePresses.contains(pressing.tool) || result["dispatched"] == .bool(false),
              result["dispatched"] != .bool(true), let code = result["error"]?.objectValue?["code"]?.stringValue,
              Self.chromePageMoved.contains(code) || code == "node_not_visible",
              case .int(let tab)? = result["tabId"], case .int(let sequence)? = result["userSequence"] else { return response }
        var view = pressing.asked
        view["scope"] = pressing.page?.scope.map(JSONValue.string) ?? view["scope"]
        let fresh = await freshChromePage(after: "browser.chrome_snapshot", tab: tab, sequence: .int(sequence), input: view,
                                          surface: pressing.surface, turn: pressing.turn, run: run)
        return (Self.changedChromeTarget(pressing, code: code, result: result, read: fresh), false)
    }

    private func attemptChromePress(_ pressing: ChromePressing, run: ChromeRun) async throws -> (result: JSONValue, went: Bool) {
        let tool = pressing.tool, turn = pressing.turn
        guard Self.chromePresses.contains(tool), !Self.inputBool(pressing.asked["dry_run"]) else { return (try await run(tool, pressing.call), true) }
        if turn.personAct != nil {
            guard let terms = Self.chromeTerms(pressing.asked, tool: tool, turn: turn) else {
                return try await sendPress(pressing, does: nil, run: run)
            }
            return try await pressOnTerms(pressing, terms: terms, run: run)
        }
        let insideOnly = Self.inputBool(pressing.asked["only_inside"])
        if !insideOnly, try await sendsUnasked(turn) {
            if let looked = await lookBeforeRepeating(pressing, run: run) { return (looked, false) }
            return try await sendPress(pressing, does: nil, run: run)
        }
        if !insideOnly, let looked = await lookBeforeRepeating(pressing, run: run) { return (looked, false) }
        if tool != "browser.chrome_drag", let inside = try await pressInside(pressing, run: run) { return (inside, true) }
        let (scene, stop, read) = await readPressScene(pressing, tab: pressing.page?.tab, run: run)
        guard let scene else { return (stop, false) }
        guard let row = pressing.row, let page = pressing.page, let now = Self.onlyRow(row, from: page, in: scene) else {
            return (changedChromeScene(pressing, scene: scene, read: read), false)
        }
        var ready = pressing
        var onto: ChromePageMirror.Row?
        if tool == "browser.chrome_drag" {
            guard let target = pressing.onto, let place = Self.onlyRow(target, from: page, in: scene), place.acts.contains("drop") else {
                return (changedChromeScene(pressing, scene: scene, read: read), false)
            }
            onto = place
            ready.call["target_node_id"] = .string(place.node)
        }
        if !pressing.held {
            ready.call["node_id"] = .string(now.node)
            ready.call["snapshot_id"] = .string(scene.snapshotID)
        }
        let (does, total, why) = try await judgePress(ready, row: now, onto: onto, scene: scene)
        if does == .nothing { return try await sendPress(ready, does: does, run: run) }
        if insideOnly {
            return (Self.failure("sets_off", "It " + does.words + ". It was asked to go only if nothing leaves the page, so nothing was sent.",
                extra: ["sets_off": .string(does.rawValue)]), false)
        }
        let terms = PagePress(does: does, origin: Self.chromeOrigin(scene.url) ?? scene.url, page: Self.pressedPage(scene.url), control: now.label,
            role: now.role, row: now.number, identity: now.identity, onto: onto?.label, ontoIdentity: onto?.identity, ontoRole: onto?.role,
            total: total, holds: Self.pressHolds(scene, now, onto: onto, total: total), tab: scene.tab,
            read: pressing.read ?? page.snapshotID, why: why)
        return (.object([PagePress.asks: terms.fields]), false)
    }

    func chromePressing(_ tool: String, _ call: [String: JSONValue], surface: String, turn: Turn) -> ChromePressing {
        let terms = Self.chromeTerms(call, tool: tool, turn: turn)
        let page = ChromePageMirror.page(tab: Self.chromeTabID(call["tab_id"]), dataRoot: securityCenter.dataRoot, session: turn.verifiedSessionID)
            .flatMap { $0.snapshotID == (terms?.read ?? call["snapshot_id"]?.stringValue) ? $0 : nil }
        let node = (call["node_id"] ?? call["target_node_id"])?.stringValue
        let row = page?.rows.first { $0.node == node }
        return ChromePressing(tool: tool, call: call, asked: call, page: page, row: row, held: false, surface: surface, turn: turn)
    }

    static func chromeTerms(_ input: [String: JSONValue], tool: String, turn: Turn) -> PagePress? {
        turn.personAct == nil ? nil : PagePress(tool: tool, input: input)
    }

    private func sendsUnasked(_ turn: Turn) async throws -> Bool {
        let policy = try await TrustCenter(dataRoot: securityCenter.dataRoot).loadTrustPolicyChecked()
        return PermissionLaw.verdict(.send, posture: PermissionLaw.posture(policy, turn: turn)) == .auto
    }

    private func pressInside(_ pressing: ChromePressing, run: ChromeRun) async throws -> JSONValue? {
        var inside = pressing
        inside.call["__only_inside"] = .bool(true)
        do {
            let result = try await sendPress(inside, does: .nothing, run: run).result
            return result.objectValue?["error"]?.objectValue?["code"] == .string(Self.chromeEffectNotShown) ? nil : result
        } catch ChromeControlRuntimeError.extensionRejected(let code, _) where code == Self.chromeEffectNotShown { return nil }
    }

    private func sendPress(_ pressing: ChromePressing, does: SetOff?, run: ChromeRun) async throws -> (result: JSONValue, went: Bool) {
        func unseen() -> String {
            if let press = pressing.unseen(securityCenter.dataRoot) { ChromeUnseenPress.note(press) }
            let look = switch does {
            case .buys?: "Look for the order: a confirmation or an order number on the page, or the order in the site's own list."
            case .sends?: "Look for what it sent: on the page, or in the site's own list of what was sent."
            case .deletes?: "Look whether what it deletes is still there."
            case .signsIn?: "Look whether the page now shows it signed in or accepted."
            case .nothing?: "Look at the page as it is now."
            case .cannotTell?, nil: "If it sends or buys something, look for its confirmation on the page or in the site's own list of sent things or orders."
            }
            return look + " The same press again shows the page first instead of going."
        }
        do {
            let result = try await run(pressing.tool, pressing.call)
            guard case .object(var fields) = result, fields["outcome"] == .string("outcome_unknown") else { return (result, true) }
            fields["look_for"] = .string(unseen())
            return (.object(fields), true)
        } catch ChromeControlRuntimeError.outcomeUnknown(let action, let reason, let remedy) {
            throw ChromeControlRuntimeError.outcomeUnknown(action: action, reason: reason + " " + unseen(), remedy: remedy)
        }
    }

    private func lookBeforeRepeating(_ pressing: ChromePressing, run: ChromeRun) async -> JSONValue? {
        guard let press = pressing.unseen(securityCenter.dataRoot), let at = ChromeUnseenPress.take(press), let page = pressing.page else { return nil }
        let fresh = await freshChromePage(after: pressing.tool, tab: page.tab, sequence: pressing.call["expected_user_sequence"], input: pressing.asked, surface: pressing.surface,
                                          turn: pressing.turn, run: run)
        return Self.failure("press_unconfirmed", "This press went out at \(at.formatted(date: .omitted, time: .standard)) and its end was not seen, so it was not "
            + "sent again. This is the page now. If it shows that the press did not go through, press again and it goes.",
            extra: ["page": .string(fresh.text)])
    }

    private func readPressScene(_ pressing: ChromePressing, tab: Int64?, run: ChromeRun) async -> (ChromePageMirror.Page?, JSONValue, ChromeReadback?) {
        guard let tab else {
            return (nil, Self.failure("no_page_read", "I need to read the page before pressing this control. Nothing was sent. "
                + "Read the tab with chrome.snapshot and press it by its row there."), nil)
        }
        let view: [String: JSONValue] = ["scope": .string("page"), "max_nodes": .int(2_000), "max_text_chars": .int(200_000)]
        let read = await freshChromePage(after: pressing.tool, tab: tab, sequence: pressing.call["expected_user_sequence"],
                                         input: view, surface: pressing.surface, publish: false, turn: pressing.turn, run: run)
        guard let page = read.snapshot?.objectValue, let id = page["snapshotId"]?.nonemptyString, let projection = read.projection else {
            return (nil, read.failure ?? Self.failure("chrome_page_unavailable", "I couldn't read the control. Nothing was sent. " + read.text), nil)
        }
        let scene = ChromePageMirror.Page(tab: tab, title: ChromePageText.safe(page["title"]?.scalarText ?? ""),
            url: ChromePageText.safe(page["url"]?.scalarText ?? ""), snapshotID: id, text: read.text, rows: projection.rows,
            scope: "page", document: page["documentId"]?.nonemptyString, sequence: page["userSequence"]?.strictInt64)
        return (scene, .null, read)
    }

    private func changedChromeScene(_ pressing: ChromePressing, scene: ChromePageMirror.Page, read: ChromeReadback?, code: String = "page_changed") -> JSONValue {
        guard let read else { return Self.failure(code, "The control changed. Nothing was sent.") }
        ChromePageMirror.publish(scene, dataRoot: securityCenter.dataRoot, session: pressing.turn.verifiedSessionID)
        var result: [String: JSONValue] = ["tabId": .int(scene.tab)]
        result["userSequence"] = scene.sequence.map(JSONValue.int)
        return Self.changedChromeTarget(pressing, code: code, result: result, read: read)
    }

    private static func onlyRow(_ row: ChromePageMirror.Row, from page: ChromePageMirror.Page, in scene: ChromePageMirror.Page) -> ChromePageMirror.Row? {
        guard page.url == scene.url, row.place != nil, let identity = row.identity else { return nil }
        let rows = ChromePageMirror.again(row, from: page, in: scene)
        guard rows.count == 1, rows[0].identity == identity, rows[0].accountContext == row.accountContext else { return nil }
        return rows[0]
    }

    private func judgePress(_ pressing: ChromePressing, row: ChromePageMirror.Row, onto: ChromePageMirror.Row?,
                            scene: ChromePageMirror.Page) async throws -> (does: SetOff, total: String?, why: String?) {
        let verb = pressing.tool.replacingOccurrences(of: "browser.chrome_", with: "")
        var step: [String: JSONValue] = ["verb": .string(verb), "target": .string(row.label), "role": .string(row.role)]
        step["row"] = row.number.map(JSONValue.string)
        step["key"] = pressing.call["key"]
        step["onto"] = onto.map { .string($0.label) }
        do {
            let said = try await SetsOffJudge.judge(.object(step), window: Self.pressWindow(scene, row), turn: pressing.turn, surface: pressing.surface)
            let total = said.does == .buys ? said.total.flatMap { total in Self.flat(scene.text).contains(Self.flat(total)) ? Self.flat(total) : nil } : nil
            return (said.does, total, nil)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return (.cannotTell, nil, "the question what it sets off had no answer: " + error.localizedDescription)
        }
    }

    private func pressOnTerms(_ pressing: ChromePressing, terms: PagePress, run: ChromeRun) async throws -> (result: JSONValue, went: Bool) {
        let (scene, stop, read) = await readPressScene(pressing, tab: terms.tab, run: run)
        guard let scene else { return (stop, false) }
        func changed(_ what: String) -> (result: JSONValue, went: Bool) {
            (Self.failure("terms_changed", "The yes was for “\(terms.title)”, and \(what). Nothing was pressed. Pressing it again asks with what the page "
                + "shows now."), false)
        }
        guard Self.pressedPage(scene.url) == terms.page else { return changed("the tab is now at " + scene.url) }
        func find(_ identity: String?, label: String, role: String) -> ChromePageMirror.Row? {
            guard let identity else { return nil }
            return scene.rows.first {
                $0.identity == identity && $0.role == role && ChromePageMirror.norm($0.label) == ChromePageMirror.norm(label)
            }
        }
        guard let row = find(terms.identity, label: terms.control, role: terms.role),
              !pressing.held || pressing.row?.identity == row.identity else {
            return (changedChromeScene(pressing, scene: scene, read: read, code: "terms_changed"), false)
        }
        var onto: ChromePageMirror.Row?
        if pressing.tool == "browser.chrome_drag" {
            guard let label = terms.onto, let role = terms.ontoRole,
                  let target = find(terms.ontoIdentity, label: label, role: role), target.acts.contains("drop") else {
                return (changedChromeScene(pressing, scene: scene, read: read, code: "terms_changed"), false)
            }
            onto = target
        }
        if let total = terms.total, !Self.flat(scene.text).contains(total) { return changed("the page no longer shows \(total)") }
        guard Self.pressHolds(scene, row, onto: onto, total: terms.total) == terms.holds else {
            return changed(terms.total.map { "what the page says about \($0), or the form, reads differently now" } ?? "the form reads differently now")
        }
        var ready = ChromePressing(tool: pressing.tool, call: pressing.call, asked: pressing.asked, page: scene, row: row, held: pressing.held,
                                   read: pressing.read, surface: pressing.surface, turn: pressing.turn)
        if !pressing.held {
            ready.call["__chrome_exact"] = .bool(true)
            ready.call["tab_id"] = .int(scene.tab)
            ready.call["expected_user_sequence"] = scene.sequence.map(JSONValue.int)
            ready.call["snapshot_id"] = .string(scene.snapshotID)
            ready.call["node_id"] = .string(row.node)
            if let onto { ready.call["target_node_id"] = .string(onto.node) }
        }
        return try await sendPress(ready, does: terms.does, run: run)
    }

    private static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private static func pressedPage(_ url: String) -> String {
        String((MacInjectionArgRedaction.sha256(url) ?? url).prefix(12))
    }

    private static func pressHolds(_ page: ChromePageMirror.Page, _ row: ChromePageMirror.Row, onto: ChromePageMirror.Row?, total: String?) -> String {
        let lines = page.text.components(separatedBy: "\n")
        let ranges = ChromePageText.rowRanges(lines)
        func evidence(_ target: ChromePageMirror.Row) -> String {
            let words = endpointEvidence(page, target, total: total, lines: lines, ranges: ranges)
            guard onto != nil, let path = target.place?.path else { return words }
            return path + "\n" + words
        }
        let source = evidence(row)
        let whole = onto.map { "\(source.utf8.count):" + source + evidence($0) } ?? source
        return String((MacInjectionArgRedaction.sha256(whole) ?? whole).prefix(12))
    }

    private static func endpointEvidence(_ page: ChromePageMirror.Page, _ row: ChromePageMirror.Row, total: String?,
                                         lines: [String], ranges: [Range<Int>]) -> String {
        let form = row.place?.path == nil ? nil : row.place?.form
        let fields = Set(page.rows.filter { form != nil && $0.place?.form == form && !$0.acts.isDisjoint(with: ["fill", "clear", "select", "set_checked"]) }
            .compactMap(\.renderedNumber))
        let kept = ranges.compactMap { range -> String? in
            let said = flat(lines[range].joined(separator: "\n"))
            guard let cut = said.firstIndex(of: " ") else { return nil }
            let words = String(said[said.index(after: cut)...])
            return fields.contains(String(said[..<cut])) || total.map { words.contains($0) } == true ? words : nil
        }
        var place = [row.place?.origin, row.place?.key, row.place?.section].map { $0 ?? "" }
        if let account = row.accountContext { place.append(account) }
        if let nearby = row.nearby { place.append(nearby) }
        let alike = page.rows.count { $0.role == row.role && ChromePageMirror.norm($0.label) == ChromePageMirror.norm(row.label) }
        let neighbors = alike > 1 ? pressNeighbors(row, lines, ranges) : []
        return (place + kept + neighbors).joined(separator: "\n")
    }

    private static func pressNeighbors(_ row: ChromePageMirror.Row, _ lines: [String], _ ranges: [Range<Int>]) -> [String] {
        guard let own = row.renderedNumber.flatMap({ number in ranges.first { flat(lines[$0.lowerBound]).hasPrefix(number + " ") } }) else { return [] }
        let starts = Set(ranges.map(\.lowerBound))
        return lines.indices[max(0, own.lowerBound - 3)..<min(lines.count, own.upperBound + 2)].map { index in
            let said = flat(lines[index])
            return starts.contains(index) ? said.split(separator: " ", maxSplits: 1).dropFirst().joined() : said
        }
    }

    private static func pressWindow(_ page: ChromePageMirror.Page, _ row: ChromePageMirror.Row) -> String {
        let most = 24_000, text = page.text
        guard text.count > most else { return text }
        let lines = text.components(separatedBy: "\n")
        let at = row.number.flatMap { number in ChromePageText.rowRanges(lines).first { flat(lines[$0.lowerBound]).hasPrefix(number + " ") }?.lowerBound }
        let before = lines[..<(at ?? 0)].joined(separator: "\n"), after = lines[(at ?? 0)...].joined(separator: "\n")
        return String(text.prefix(4_000)) + "\n[part of the page left out]\n" + String(before.suffix(10_000)) + "\n" + String(after.prefix(10_000))
            + "\n[the rest of the page left out]"
    }
}
