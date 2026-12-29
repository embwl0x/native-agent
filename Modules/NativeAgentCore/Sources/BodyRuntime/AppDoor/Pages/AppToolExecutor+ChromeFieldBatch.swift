import Foundation
import NativeAgentCore
import MindCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeFieldBatch.swift` | `runChromeFieldsCall`; one form held from its first field to its send, which `pressChrome` sends |

private enum ChromeFieldValue {
    case text(String), checked(Bool), choices([String])

    var tool: String {
        switch self {
        case .text: "browser.chrome_fill"
        case .checked: "browser.chrome_set_checked"
        case .choices: "browser.chrome_select"
        }
    }

    var asked: (act: String, key: String, value: JSONValue) {
        switch self {
        case .text(let text): ("fill", "value", .string(text))
        case .checked(let on): ("set_checked", "checked", .bool(on))
        case .choices(let words): ("select", "choices", .array(words.map(JSONValue.string)))
        }
    }

    var input: [String: JSONValue] {
        if case .choices(let words) = self { return ["values": .array(words.map(JSONValue.string))] }
        return [asked.key: asked.value]
    }
}

private struct ChromeFieldStep {
    let id: String, label: String
    var row: ChromePageMirror.Row
    var value: ChromeFieldValue?
    var satisfied = false, sent = false
    var reads: String?

    var shown: String { ChromePageText.safe(label) }

    var kept: String {
        guard case .text(let asked)? = value, let reads, reads != asked else { return "" }
        return " (the field shows it as \"" + ChromePageText.safe(String(reads.prefix(200))) + "\")"
    }
}

private struct ChromeFieldPlan {
    var page: ChromePageMirror.Page
    var fields: [ChromeFieldStep]
    var submit: ChromeFieldStep?
    var enter: String?
}

private struct ChromeFieldStop: Error { let reason: String }

private final class ChromeFieldBatch {
    let actionId: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution
    let holdID = UUID().uuidString
    var tab: Int64?, origin: String?, held = false
    var navigationDocument: JSONValue?, navigationURL: JSONValue?, navigationTimingOrigin: JSONValue?
    var head: [String] = [], receipts: [JSONValue] = [], lines: [String] = []
    var lastTool: String
    var takeover: [String: JSONValue]?, followUpRefusal: JSONValue?, sent: [String: JSONValue]?
    var read: String?, unsent: JSONValue?
    var remedy: JSONValue? { receipts.last?.objectValue?["remedy"].flatMap { $0 == .null ? nil : $0 } }

    init(tab: Int64?, actionId: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) {
        self.tab = tab; self.actionId = actionId; self.input = input; self.surface = surface; self.turn = turn; self.execution = execution
        lastTool = actionId
    }
}

extension AppToolExecutor {
    static let chromePageMoved: Set<String> = ["snapshot_stale", "node_stale", "node_identity_changed", "form_changed", "section_changed",
        "page_changed", "page_agent_unavailable", "page_agent_loading"]

    public func runChromeFieldsCall(actionId: String, input: [String: JSONValue], fields: ChromeFields, direct: Bool,
                                    surface: String, turn: Turn, execution: AppActionExecution, run: ChromeRun) async throws -> JSONValue {
        let batch = ChromeFieldBatch(tab: Self.chromeTabID(input["tab_id"]), actionId: actionId, input: input, surface: surface, turn: turn,
                                     execution: execution)
        let terms = Self.chromeTerms(input, tool: actionId, turn: turn)
        batch.origin = terms?.origin
        if actionId == "browser.chrome_navigate", terms == nil {
            var open = input
            open.removeValue(forKey: "fields"); open.removeValue(forKey: "submit")
            let opened = try await run(actionId, open)
            batch.receipts.append(opened)
            guard case .object(let row) = opened, row["outcome"] == .string("succeeded"),
                  case .int(let granted)? = row["tabId"] else { return opened }
            batch.tab = granted
            batch.navigationDocument = row["documentId"]; batch.navigationURL = row["url"]
            batch.navigationTimingOrigin = row["receipt"]?.objectValue?["timings"]?.objectValue?["startedAtMs"]
            batch.head.append(Self.chromeReceiptLine(actionId, row))
            let asked = input["url"]?.scalarText ?? "", arrived = row["url"]?.stringValue ?? ""
            guard Self.chromeSameSite(asked, arrived) else {
                return chromeFieldsRefused(batch, "Nothing was filled: " + ChromePageText.safe(asked) + " opened " + ChromePageText.safe(arrived)
                    + ", which is another site.")
            }
            batch.origin = Self.chromeOrigin(arrived)
        }
        let snapshotAdmission = await chromeFollowUpCheck("browser.chrome_snapshot", surface: surface, turn: turn)
        if case .object(var stop)? = snapshotAdmission.refusal {
            stop["completed"] = .array(batch.head.map(JSONValue.string))
            stop["receipt"] = .array(batch.receipts)
            stop["effects"] = .string(batch.head.isEmpty ? "none" : "occurred")
            return .object(stop)
        }
        let seen = ChromePageMirror.page(tab: batch.tab, dataRoot: securityCenter.dataRoot, session: turn.verifiedSessionID)
        if let terms, seen?.snapshotID != terms.read,
           (fields.pairs.map(\.label) + [fields.submit].compactMap { $0 }).contains(where: { Int($0) != nil }) {
            return chromeFieldsRefused(batch, "Nothing was filled: this call names rows by the numbers of a page read that is gone. Read the tab "
                + "again and ask with the rows it shows.")
        }
        batch.origin = batch.origin ?? seen.flatMap { Self.chromeOrigin($0.url) }
        var plan: ChromeFieldPlan
        let ok: Bool
        do {
            plan = try await planChromeFields(fields, seen: seen, batch: batch, run: run)
            batch.read = (seen ?? plan.page).snapshotID
            plan = try await holdChromeFields(plan, batch: batch, run: run)
            ok = await sendChromeFields(&plan, batch: batch, run: run)
            await releaseChromeForm(batch)
        } catch let stop as ChromeFieldStop {
            await releaseChromeForm(batch)
            return chromeFieldsRefused(batch, "Nothing was filled. " + stop.reason)
        } catch {
            await releaseChromeForm(batch)
            batch.receipts.append(ChatToolOutcome.failure(error: error, tool: actionId))
            return chromeFieldsRefused(batch, "The page could not be held, so nothing was filled: " + ChromePageText.safe(error.localizedDescription))
        }
        if let unsent = batch.unsent, case .object(var fields) = unsent {
            if fields["outcome"] == .string("refused") {
                if let refused = fields["receipt"] { batch.receipts.append(refused) }
                fields["receipt"] = .array(batch.receipts)
                fields["fields"] = .string(batch.lines.joined(separator: " · "))
            }
            if !batch.lines.isEmpty { fields["filled_first"] = .string(batch.lines.joined(separator: " · ")) }
            if fields[PagePress.asks] == nil, batch.receipts.contains(where: { $0.objectValue?["outcome"] == .string("succeeded") }) {
                fields["effects"] = .string("occurred")
            }
            return .object(fields)
        }
        return await chromeFieldsResult(plan, ok: ok, direct: direct, batch: batch, run: run)
    }

    static func chromeOrigin(_ address: String) -> String? {
        guard let url = URL(string: address), let scheme = url.scheme, let host = url.host() else { return nil }
        return scheme.lowercased() + "://" + host.lowercased() + (url.port.map { ":\($0)" } ?? "")
    }

    private static func chromeSameSite(_ asked: String, _ arrived: String) -> Bool {
        guard let from = URL(string: asked), let to = URL(string: arrived), let host = from.host()?.lowercased() else { return true }
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        return bare(host) == to.host().map { bare($0.lowercased()) } && (from.scheme?.lowercased() == to.scheme ? from.port == to.port : to.scheme == "https")
    }

    private func releaseChromeForm(_ batch: ChromeFieldBatch) async {
        guard batch.held, let tab = batch.tab else { return }
        let runtime = chrome(), turn = batch.turn, context = MacOperationContext(dataRoot: securityCenter.dataRoot)
        let payload: [String: JSONValue] = ["tabId": .int(tab), "holdId": .string(batch.holdID)]
        await settle {
            _ = try? await runtime.performInConversation(.releaseForm, payload: payload, verifiedSessionID: turn.verifiedSessionID,
                                                         turn: turn, context: context)
        }
    }

    private func readChromeFieldsPage(_ batch: ChromeFieldBatch, run: ChromeRun) async throws -> ChromePageMirror.Page {
        var read: [String: JSONValue] = ["tab_id": batch.tab.map(JSONValue.int) ?? .null, "scope": .string("page")]
        read["__chrome_document_id"] = batch.navigationDocument
        read["__chrome_page_url"] = batch.navigationURL
        read["__chrome_navigation_started_at_ms"] = batch.navigationTimingOrigin
        let snapshot = try await run("browser.chrome_snapshot", read)
        batch.receipts = batch.receipts.map { receipt in
            guard case .object(let row) = receipt else { return receipt }
            return .object(Self.chromeNavigationReadTiming(row, snapshot: snapshot))
        }
        batch.navigationTimingOrigin = nil
        guard case .object(let row) = snapshot, case .int(let id)? = row["tabId"],
              case .string(let snapshotID)? = row["snapshotId"], !snapshotID.isEmpty else {
            throw ToolFailureError("Chrome page unavailable: " + (ChatToolOutcome.explanation(snapshot)
                ?? "The snapshot did not provide a tab and snapshot identity."),
                effects: .none, owner: "Chrome page snapshot", code: "chrome_page_unavailable")
        }
        batch.tab = id
        batch.navigationDocument = nil; batch.navigationURL = nil
        mirrorChromePage(snapshot, projection: ChromePageText.project(snapshot, turn: batch.turn), turn: batch.turn)
        guard let page = ChromePageMirror.page(tab: id, dataRoot: securityCenter.dataRoot, session: batch.turn.verifiedSessionID),
              page.snapshotID == snapshotID else {
            throw ToolFailureError("""
                Chrome's returned snapshot could not publish its matching page mirror. Read the tab after repairing its snapshot; do not repeat fields \
                already sent.
                """,
                effects: .none, owner: "Chrome page mirror", code: "chrome_page_unavailable")
        }
        let origin = Self.chromeOrigin(page.url)
        guard batch.origin == nil || batch.origin == origin else {
            throw ChromeFieldStop(reason: "The tab is now at \(page.url), no longer on \(batch.origin ?? "the site that was opened").")
        }
        batch.origin = origin
        return page
    }

    private func planChromeFields(_ fields: ChromeFields, seen: ChromePageMirror.Page?, batch: ChromeFieldBatch,
                                  run: ChromeRun) async throws -> ChromeFieldPlan {
        if let seen, batch.navigationDocument == nil, batch.navigationURL == nil,
           let plan = try? chromeFieldPlan(fields, page: seen, seen: seen) { return plan }
        let page = try await readChromeFieldsPage(batch, run: run)
        return try chromeFieldPlan(fields, page: page, seen: seen ?? page)
    }

    private func chromeFieldPlan(_ fields: ChromeFields, page: ChromePageMirror.Page, seen: ChromePageMirror.Page) throws -> ChromeFieldPlan {
        let enter = fields.submit.map { ["enter", "true"].contains($0.lowercased()) } ?? false
        let button = enter ? nil : fields.submit
        var problems: [String] = []
        func rows(_ label: String, _ wants: Set<String>, admitsDisabled: Bool = false) -> [ChromePageMirror.Row] {
            let (exact, near) = ChromePageMirror.matches(label, wants: wants, in: page, seen: seen, admitsDisabled: admitsDisabled)
            if exact.isEmpty {
                problems.append("\"" + ChromePageText.safe(label) + "\": " + (near.isEmpty ? chromeFieldIssue(label, page: page, seen: seen)
                    : "no row is named exactly that. Close to it: " + ChromePageMirror.named(near) + "."))
            }
            return exact
        }
        var candidates = fields.pairs.map { rows($0.label, ["fill", "clear", "select", "set_checked"]) }
        if let button { candidates.append(rows(button, ["click"], admitsDisabled: true)) }
        guard problems.isEmpty else {
            throw ChromeFieldStop(reason: "On " + ChromePageText.safe(page.title) + ": " + problems.joined(separator: " ")
                + " Use the label as the page shows it (for a choice, the option itself, e.g. \"Medium\") or its row number.")
        }
        let labels = fields.pairs.map(\.label) + (button.map { [$0] } ?? [])
        guard let chosen = ChromePageMirror.together(candidates, submits: button != nil) else {
            let unclear = zip(labels, candidates).filter { $1.count > 1 }.map { "\"" + ChromePageText.safe($0) + "\" could be " + ChromePageMirror.named($1) }
            throw ChromeFieldStop(reason: "More than one row matches, and no single form holds them all: " + unclear.joined(separator: "; ")
                + ". Use the row number of the one that is meant.")
        }
        for (index, row) in chosen.enumerated() {
            if let block = row.actionBlock, !(index == fields.pairs.count && block.code == "node_disabled") {
                problems.append("\"" + ChromePageText.safe(labels[index]) + "\": " + block.reason)
            }
            if let twin = chosen[..<index].firstIndex(where: { $0.node == row.node }) {
                problems.append("\"\(ChromePageText.safe(labels[twin]))\" and \"\(ChromePageText.safe(labels[index]))\" are the same row.")
            }
        }
        let places = chosen.map(\.place)
        if Set(places.map { "\($0?.frame ?? -1) \($0?.document ?? "")" }).count > 1 {
            problems.append("These rows are in different frames of the page; fill one frame at a time.")
        }
        var steps: [ChromeFieldStep] = []
        for (index, pair) in fields.pairs.enumerated() {
            let row = chosen[index], value: ChromeFieldValue
            if row.acts.contains("select") { value = .choices([pair.value]) }
            else if row.acts.contains("set_checked"), !row.acts.contains("fill") {
                guard let on = Self.yesOrNo(.string(pair.value)) else {
                    problems.append("\"" + ChromePageText.safe(pair.label) + "\" is turned on or off: give it yes or no, not \""
                        + ChromePageText.safe(String(pair.value.prefix(80))) + "\".")
                    continue
                }
                value = .checked(on)
            } else { value = .text(pair.value) }
            steps.append(ChromeFieldStep(id: "f\(index)", label: pair.label, row: row, value: value))
        }
        let order = Dictionary(page.rows.enumerated().map { ($1.node, $0) }, uniquingKeysWith: { first, _ in first })
        steps.sort { order[$0.row.node, default: 0] < order[$1.row.node, default: 0] }
        let key = steps.last { $0.row.acts.contains("keypress") }?.id
        if enter, key == nil { problems.append("Enter is pressed in a filled text field, and none of these is one. Name the button to press.") }
        guard problems.isEmpty else { throw ChromeFieldStop(reason: problems.joined(separator: " ")) }
        return ChromeFieldPlan(page: page, fields: steps,
            submit: button.map { ChromeFieldStep(id: "submit", label: $0, row: chosen[fields.pairs.count]) }, enter: enter ? key : nil)
    }

    private func chromeFieldIssue(_ target: String, page: ChromePageMirror.Page, seen: ChromePageMirror.Page) -> String {
        let shown = ChromePageMirror.matches(target, wants: [], in: page, seen: seen).exact
        guard let row = shown.first else { return "no matching row was observed in this read." }
        return shown.count == 1 ? row.actionBlock?.reason ?? "that row does not offer this action."
            : "more than one observed row matches, and none offers this action: " + ChromePageMirror.named(shown) + "."
    }

    private func chromeFieldsRefused(_ batch: ChromeFieldBatch, _ why: String) -> JSONValue {
        var refused: [String: JSONValue] = ["ok": .bool(false), "error": .string("fields_not_sent"), "receipt": .array(batch.receipts),
                                            "reason": .string((batch.head + [why]).joined(separator: "\n"))]
        refused["remedy"] = batch.remedy
        return .object(refused)
    }

    private func holdChromeFields(_ plan: ChromeFieldPlan, batch: ChromeFieldBatch, run: ChromeRun) async throws -> ChromeFieldPlan {
        do { return try await heldChromeFields(plan, batch: batch) }
        catch ChromeControlRuntimeError.extensionRejected(let code, _) where Self.chromePageMoved.contains(code) {
            return try await heldChromeFields(try await foundAgain(plan, batch: batch, run: run), batch: batch)
        }
    }

    private func foundAgain(_ plan: ChromeFieldPlan, batch: ChromeFieldBatch, run: ChromeRun) async throws -> ChromeFieldPlan {
        var next = plan
        next.page = try await readChromeFieldsPage(batch, run: run)
        func again(_ step: ChromeFieldStep) throws -> ChromePageMirror.Row {
            let rows = ChromePageMirror.again(step.row, from: plan.page, in: next.page)
            if rows.count == 1 { return rows[0] }
            let named = rows.isEmpty ? next.page.rows.filter { $0.role == step.row.role && ChromePageMirror.norm($0.label) == ChromePageMirror.norm(step.row.label) }
                : rows
            throw ChromeFieldStop(reason: "The page changed, and \"\(step.shown)\" is no longer in the form that was read."
                + (named.isEmpty ? "" : " Rows with its name now: " + ChromePageMirror.named(named) + "."))
        }
        for index in next.fields.indices { next.fields[index].row = try again(next.fields[index]) }
        if let submit = next.submit { next.submit?.row = try again(submit) }
        let places = (next.fields + (next.submit.map { [$0] } ?? [])).compactMap(\.row.place)
        guard Set(places.map(\.document)).count <= 1 else {
            throw ChromeFieldStop(reason: "The page changed, and these rows are no longer in one frame of it.")
        }
        return next
    }

    private func heldChromeFields(_ plan: ChromeFieldPlan, batch: ChromeFieldBatch) async throws -> ChromeFieldPlan {
        var held = plan
        guard let place = (plan.fields.first ?? plan.submit)?.row.place else { throw ChromeControlRuntimeError.invalidResponse }
        func control(_ step: ChromeFieldStep) throws -> JSONValue {
            guard let element = step.row.element else { throw ChromeControlRuntimeError.invalidResponse }
            var control: [String: JSONValue] = ["id": .string(step.id), "element": .string(element), "label": .string(String(step.label.prefix(500))),
                                                "act": .string("click")]
            if let asked = step.value?.asked { control["act"] = .string(asked.act); control[asked.key] = asked.value }
            return .object(control)
        }
        var payload: [String: JSONValue] = ["tabId": .int(plan.page.tab), "frameId": .int(place.frame), "documentId": .string(place.document),
                                            "holdId": .string(batch.holdID), "fields": .array(try plan.fields.map(control))]
        payload["submit"] = try plan.submit.map(control)
        if let sequence = batch.input["expected_user_sequence"], sequence != .null { payload["expectedUserSequence"] = sequence }
        else { payload["expectedUserSequence"] = plan.page.sequence.map(JSONValue.int) }
        batch.tab = plan.page.tab
        batch.held = true
        let reply = try await chrome().performInConversation(.holdForm, payload: payload, verifiedSessionID: batch.turn.verifiedSessionID,
            turn: batch.turn.with(\.chromeOrigin, AppActionEnvironment.securityOrigin(turn: batch.turn, surface: batch.surface)),
            context: batch.execution.macOperation(dataRoot: securityCenter.dataRoot))
        guard let result = reply.objectValue?["result"]?.objectValue, case .array(let answers)? = result["controls"] else {
            throw ChromeControlRuntimeError.invalidResponse
        }
        let byID = Dictionary(answers.compactMap { $0.objectValue }.compactMap { answer in answer["id"]?.stringValue.map { ($0, answer) } },
                              uniquingKeysWith: { first, _ in first })
        let steps = held.fields + (held.submit.map { [$0] } ?? [])
        let issues = steps.compactMap { step in
            byID[step.id]?["issue"]?.objectValue?["reason"]?.stringValue.map { "\"\(step.shown)\": \(ChromePageText.safe($0))" }
        }
        guard issues.isEmpty, result["held"] == .bool(true) else {
            throw ChromeFieldStop(reason: issues.isEmpty ? "Chrome did not hold the form." : issues.joined(separator: " "))
        }
        for index in held.fields.indices {
            let answer = byID[held.fields[index].id]
            held.fields[index].satisfied = answer?["satisfied"] == .bool(true)
            if case .text(let asked)? = held.fields[index].value { held.fields[index].reads = asked.utf16.count > 500 ? nil : answer?["reads"]?.stringValue }
            if let chosen = answer?["chosen"]?.arrayValue?.compactMap(\.stringValue), chosen.allSatisfy({ $0.utf16.count <= 1_024 }) {
                held.fields[index].value = .choices(chosen)
            }
            if held.fields[index].sent, !held.fields[index].satisfied {
                throw ChromeFieldStop(reason: "The page changed, and \"\(held.fields[index].shown)\" no longer holds what was put there"
                    + Self.chromeReads(answer) + ".")
            }
        }
        return held
    }

    private static func chromeReads(_ answer: [String: JSONValue]?) -> String {
        answer?["reads"]?.stringValue.map { ": it reads \"\(ChromePageText.safe(String($0.prefix(200))))\"" } ?? ""
    }

    private func sendChromeFields(_ plan: inout ChromeFieldPlan, batch: ChromeFieldBatch, run: ChromeRun) async -> Bool {
        for index in plan.fields.indices {
            if plan.fields[index].satisfied, !plan.fields[index].sent {
                batch.lines.append("✓ " + plan.fields[index].shown + Self.chromeRowPlace(plan.fields[index].row) + " already so" + plan.fields[index].kept)
                plan.fields[index].sent = true
                continue
            }
            let step = plan.fields[index]
            guard let value = step.value, let result = await actOnHeldForm(value.tool, id: step.id, extra: value.input, shown: step.shown,
                                                                         plan: &plan, batch: batch, run: run) else { return false }
            plan.fields[index].sent = true
            plan.fields[index].satisfied = true
            plan.fields[index].reads = result["landed"] == .string("reformatted") ? result["valueAfter"]?.stringValue : nil
            batch.lines.append("✓ " + step.shown + Self.chromeRowPlace(plan.fields[index].row) + plan.fields[index].kept)
            noteChromeForm(result["form"]?.objectValue, after: step.shown, plan: &plan, batch: batch)
        }
        let changed = plan.fields.filter { !$0.satisfied }
        guard let submit = plan.submit else {
            guard let key = plan.enter else { return changed.isEmpty }
            return await sendHeldForm("browser.chrome_keypress", id: key, extra: ["key": .string("Enter")], shown: "Enter", verb: "Enter",
                                      plan: &plan, batch: batch, run: run)
        }
        return await sendHeldForm("browser.chrome_click", id: submit.id, extra: [:], shown: "click " + submit.shown, verb: "Click",
                                  plan: &plan, batch: batch, run: run)
    }

    private func noteChromeForm(_ form: [String: JSONValue]?, after shown: String, plan: inout ChromeFieldPlan, batch: ChromeFieldBatch) {
        for case .object(let change) in form?["changed"]?.arrayValue ?? [] {
            guard let id = change["id"]?.stringValue, let index = plan.fields.firstIndex(where: { $0.id == id }) else { continue }
            plan.fields[index].satisfied = change["satisfied"] == .bool(true)
            guard plan.fields[index].sent else { continue }
            batch.lines.append((plan.fields[index].satisfied ? "" : "✗ ") + "\(shown) changed \(plan.fields[index].shown)" + Self.chromeReads(change))
        }
        let appeared = (form?["appeared"]?.arrayValue ?? []).compactMap(\.stringValue).map { "\"" + ChromePageText.safe($0) + "\"" }
        if !appeared.isEmpty { batch.lines.append("\(shown) brought up " + appeared.joined(separator: ", ")) }
    }

    private static func chromeRowPlace(_ row: ChromePageMirror.Row) -> String { row.number.map { " (row " + $0 + ")" } ?? "" }

    private func sendHeldForm(_ tool: String, id: String, extra: [String: JSONValue], shown: String, verb: String, plan: inout ChromeFieldPlan,
                              batch: ChromeFieldBatch, run: ChromeRun) async -> Bool {
        guard let result = await actOnHeldForm(tool, id: id, extra: extra, shown: shown, submission: true, plan: &plan, batch: batch, run: run) else {
            return false
        }
        batch.sent = result
        batch.lines.append("✓ " + shown + ". " + Self.chromeClickNote(verb, result))
        return true
    }

    private func actOnHeldForm(_ tool: String, id: String, extra: [String: JSONValue], shown: String, submission: Bool = false,
                               plan: inout ChromeFieldPlan, batch: ChromeFieldBatch, run: ChromeRun) async -> [String: JSONValue]? {
        if tool != batch.actionId {
            let admission = await chromeFollowUpCheck(tool, surface: batch.surface, turn: batch.turn, enforceAutonomy: submission ? true : nil)
            if let stop = admission.stop {
                batch.followUpRefusal = admission.refusal
                batch.lines.append("✗ " + shown + ": " + stop)
                return nil
            }
        }
        for attempt in 0..<2 {
            var call = extra
            call["tab_id"] = .int(plan.page.tab); call["snapshot_id"] = .string(batch.holdID); call["node_id"] = .string(id)
            if let sequence = batch.input["expected_user_sequence"], sequence != .null { call["expected_user_sequence"] = sequence }
            else { call["expected_user_sequence"] = plan.page.sequence.map(JSONValue.int) }
            let why: String
            var code: String?
            do {
                let result: JSONValue
                if submission {
                    let row = plan.submit?.id == id ? plan.submit?.row : plan.fields.first { $0.id == id }?.row
                    let press = try await pressChrome(ChromePressing(tool: tool, call: call, asked: batch.input, page: plan.page, row: row, held: true,
                        read: batch.read, surface: batch.surface, turn: batch.turn), run: run)
                    guard press.went else { batch.unsent = press.result; return nil }
                    result = press.result
                } else { result = try await run(tool, call) }
                batch.receipts.append(result)
                let done = result.objectValue ?? [:]
                if done["status"] == .string("yielded_to_user") { batch.takeover = done }
                if done["outcome"] == .string("succeeded") { batch.lastTool = tool; return done }
                let error = done["error"]?.objectValue
                why = ((done["reason"] ?? error?["message"] ?? done["error"] ?? done["outcome"])?.stringValue ?? "no clear outcome")
                    + Self.chromeSeenAfter(done)
                if done["outcome"] == .string("refused") { code = error?["code"]?.stringValue }
            } catch {
                batch.receipts.append(ChatToolOutcome.failure(error: error, tool: tool))
                why = error.localizedDescription
                if case ChromeControlRuntimeError.extensionRejected(let refused, _) = error { code = refused }
            }
            guard !submission, attempt == 0, let code, Self.chromePageMoved.contains(code) else {
                batch.lines.append("✗ " + shown + ": " + ChromePageText.safe(why)
                    + (code == nil ? " Not repeated; read this tab before going on." : " Nothing was sent for it."))
                return nil
            }
            do { plan = try await heldChromeFields(try await foundAgain(plan, batch: batch, run: run), batch: batch) }
            catch {
                if !(error is ChromeFieldStop) { batch.receipts.append(ChatToolOutcome.failure(error: error, tool: tool)) }
                batch.lines.append("✗ " + shown + ": " + ChromePageText.safe((error as? ChromeFieldStop)?.reason ?? error.localizedDescription)
                    + " Nothing was sent for it.")
                return nil
            }
        }
        return nil
    }

    private func chromeFieldsResult(_ plan: ChromeFieldPlan, ok: Bool, direct: Bool, batch: ChromeFieldBatch, run: ChromeRun) async -> JSONValue {
        var tab = plan.page.tab, sent = batch.sent
        if var click = sent, let opened = await openChromeLink(&click, surface: batch.surface, turn: batch.turn, run: run) {
            if case .int(let id)? = opened["tabId"] { tab = id }
            batch.receipts.append(.object(opened))
            batch.lines.append(Self.chromeClickNote("Click", click))
            sent = opened
        }
        var page = "", pageError: JSONValue?
        if direct, ok {
            let fresh = await freshChromePage(after: batch.lastTool, tab: tab, sequence: sent?["userSequence"], input: batch.input,
                surface: batch.surface, turn: batch.turn, run: run)
            if let before = batch.sent, sent?["tabId"] == before["tabId"] {
                let after = Self.chromeFollowed(before, snapshot: fresh.snapshot)
                if after != before {
                    batch.lines.append("Then: " + Self.chromeClickNote(plan.enter == nil ? "Click" : "Enter", after))
                    if let sentAt = batch.receipts.lastIndex(of: .object(before)) { batch.receipts[sentAt] = .object(after) }
                }
            }
            if tab == plan.page.tab, let last = batch.receipts.last?.objectValue {
                NativeChromeNews.readBack(fresh.snapshot, after: last, page: plan.page, hold: batch.holdID, turn: batch.turn, chrome: chrome())
            }
            page = fresh.text
            pageError = fresh.failure
        }
        let summary = (ok ? "" : "Stopped: ") + batch.lines.joined(separator: " · ")
        let text = (batch.head + [summary] + (page.isEmpty ? [] : ["", page])).joined(separator: "\n")
        if var takeover = batch.takeover {
            takeover["ok"] = .bool(false)
            takeover["receipt"] = .array(batch.receipts)
            takeover["text"] = .string(text)
            return .object(takeover)
        }
        let receipt = JSONValue.array(batch.receipts)
        var result: [String: JSONValue] = [
            "ok": .bool(ok), "outcome": .string(ok ? "succeeded" : "failed"), "tabId": .int(tab),
            "fields": .string(summary), "tool": .string(batch.actionId), "receipt": receipt,
            "verification": .string(ok ? (DeskContinuation.receiptIsUnresolved(receipt) ? "pending" : "satisfied") : "unavailable"),
        ]
        result["follow_up_refusal"] = batch.followUpRefusal
        result["page_error"] = pageError
        if !ok { result["remedy"] = batch.remedy }
        if direct { result["text"] = .string(text) }
        return .object(result)
    }
}
