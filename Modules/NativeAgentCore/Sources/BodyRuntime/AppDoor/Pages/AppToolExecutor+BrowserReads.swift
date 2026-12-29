import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AppToolExecutor+BrowserReads.swift` | Fresh and sense-backed page reads |

extension AppToolExecutor {
    static func chromeNavigationReadTiming(_ result: [String: JSONValue], snapshot: JSONValue?) -> [String: JSONValue] {
        guard case .object(var receipt)? = result["receipt"], case .object(var timings)? = receipt["timings"],
              let snapshot = snapshot?.objectValue else { return result }
        if let returned = snapshot["navigationReadReturnedMs"], returned != .null { timings["readReturnedMs"] = returned }
        if let stages = snapshot["timings"], stages != .null { timings["read"] = stages }
        receipt["timings"] = .object(timings)
        var result = result
        result["receipt"] = .object(receipt)
        return result
    }

    func freshChromePage(
        after actionId: String, tab: Int64, sequence: JSONValue?, input: [String: JSONValue], surface: String,
        navigationDocument: JSONValue? = nil, navigationURL: JSONValue? = nil, navigationTimingOrigin: JSONValue? = nil,
        scrollCursor: JSONValue? = nil, continuation: JSONValue? = nil, sourceOnly: Bool = false, publish: Bool = true, turn: Turn,
        run: (String, [String: JSONValue]) async throws -> JSONValue
    ) async -> ChromeReadback {
        let followUp = await chromeFollowUpCheck("browser.chrome_snapshot", surface: surface, turn: turn)
        if let stop = followUp.stop { return (nil, "No page attached: " + stop, nil, followUp.refusal) }
        do {
            let scope = input["scope"]?.scalarText
            var read: [String: JSONValue] = ["tab_id": .int(tab), "expected_user_sequence": sequence ?? .null,
                "scope": .string(scope == "page" ? "page" : "main_content")]
            for key in ["max_nodes", "max_text_chars", "find"] where input[key] != nil { read[key] = input[key] }
            read["__chrome_document_id"] = navigationDocument
            read["__chrome_page_url"] = navigationURL
            read["__chrome_navigation_started_at_ms"] = navigationTimingOrigin
            if let continuation {
                read["more"] = .string(try continuation.serialize(pretty: false))
            } else if actionId == "browser.chrome_scroll" {
                guard let scrollCursor, case .object(let cursor) = scrollCursor,
                      case .string? = cursor["viewportObservationId"] else {
                    return (nil, "The scroll viewport could not be read: the action supplied no viewport address. Call browser.chrome_snapshot.", nil, nil)
                }
                read["more"] = .string(try scrollCursor.serialize(pretty: false))
            }
            let snapshot = try await run("browser.chrome_snapshot", read)
            let projection = ChromePageText.project(snapshot, turn: turn, sourceOnly: sourceOnly)
            if case .object(let read) = snapshot {
                if read["read_mode"] == .string("none"), let text = read["text"]?.scalarText { return (snapshot, text, projection, nil) }
                if read["read_mode"] == .string("picture") {
                    return (snapshot, read["note"]?.scalarText ?? "This page is read as a picture; no DOM text is available.", projection, nil)
                }
            }
            if publish { mirrorChromePage(snapshot, projection: projection, turn: turn) }
            guard let page = projection.text else {
                let cause = ChatToolOutcome.explanation(snapshot).map { " (" + ChromePageText.safe($0) + ")" } ?? ""
                return (nil, "The fresh page could not be read" + cause + ". Call browser.chrome_snapshot.", projection, snapshot)
            }
            return (snapshot, page, projection, nil)
        } catch {
            return (nil, "The fresh page could not be read (" + ChromePageText.safe(error.localizedDescription)
                + "). Call browser.chrome_snapshot.", nil, ChatToolOutcome.failure(error: error, tool: "browser.chrome_snapshot"))
        }
    }

    func browserSenseRead(snapshot: JSONValue, raw: JSONValue, input: [String: JSONValue],
                                  actionID: String = "browser.chrome_snapshot",
                                  visibleCapture: BrowserVisibleCapture? = nil,
                                  target: ChromePageMirror.Row? = nil, projection: ChromePageText.VisiblePageText? = nil, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        guard case .object(let fields) = snapshot else {
            return SenseDoor.signedRaw(raw, line: "raw view · \(actionID) · snapshot unavailable")
        }
        let output: [String: JSONValue] = if case .object(let output)? = fields["output"] { output } else { fields }
        let url = output["url"]?.scalarText
        let host = url.flatMap { URL(string: $0)?.host?.lowercased() }
        let visibleBrowser = ["browser.read_text", "browser.read_links"].contains(actionID)
        let servedRaw: JSONValue
        if visibleBrowser { servedRaw = raw }
        else {
            let projection = projection ?? ChromePageText.project(snapshot, turn: turn)
            let rendered = if case .string(let text) = raw { text } else { projection.text }
            guard let rendered else {
                return SenseDoor.signedRaw(raw, line: "raw view · builtin-chrome · snapshot unavailable")
            }
            let receipt = try ChromePageText.envelope(snapshot, rendered: rendered, projection: projection, turn: turn)
            if case .object(let original) = raw, original["nodes"] != nil, case .object(let fields) = receipt {
                servedRaw = .object(original.merging(fields) { _, new in new })
            } else { servedRaw = receipt }
            let wall = ChromePageText.accessWall(fields)
            let receiptFields = receipt.objectValue
            let reason = receiptFields?["reason"]?.stringValue
            let missed = reason == "find_not_observed"
            let empty = receiptFields?["ok"] == .bool(false) || reason == "read_window_empty" || missed
            if let digest = receiptFields?["version"]?.stringValue, wall != nil || missed || (!empty && host != nil) {
                await NativeChromeNews.shared.read(snapshot, digest: digest, input: input, target: target, chrome: chrome(),
                    context: execution.macOperation(dataRoot: securityCenter.dataRoot), opensWatch: execution.invocation.readOccasion == nil)
            }
            if let wall {
                return SenseDoor.signedRaw(servedRaw, line: "raw view · builtin-chrome · \(wall.kind) page, not the page asked for")
            }
            if empty {
                return SenseDoor.signedRaw(servedRaw, line: "raw view · builtin-chrome · no readable content in this window")
            }
        }
        guard let host else {
            return SenseDoor.signedRaw(raw, line: "raw view · \(actionID) · snapshot has no site host")
        }
        var senseInput = input
        senseInput["__sense_action"] = ToolNameAliases.appAction(actionID).map(JSONValue.string)
        if !visibleBrowser {
            senseInput["tab_id"] = fields["tabId"] ?? input["tab_id"]
            senseInput["expected_user_sequence"] = fields["userSequence"] ?? input["expected_user_sequence"]
        }
        let corner = SenseCorner.site(host: host)
        let retained: JSONValue
        if visibleBrowser {
            guard let capture = visibleCapture, capture.url.absoluteString == url else {
                throw SenseFailure(code: "source_unavailable", message: "The visible browser read did not retain its captured material.")
            }
            let action = actionID == "browser.read_text" ? "browser.text" : "browser.links"
            var document: [String: JSONValue] = ["url": .string(capture.url.absoluteString),
                "title": .string(NativeAppSecretRedactor.redactText(capture.nav.title)),
                "source_action": .string(action), "source_receipt": snapshot]
            if actionID == "browser.read_text", let text = capture.text {
                document["text"] = .string(NativeAppSecretRedactor.redactText(text))
            } else if actionID == "browser.read_links", let links = capture.links {
                let retainedLinks = links.map { BrowserLink(url: NativeAppSecretRedactor.redactText($0.url),
                    text: NativeAppSecretRedactor.redactText($0.text)) }
                document["links"] = try JSONValue.fromEncodable(retainedLinks)
                document["text"] = .string(retainedLinks.map { $0.text + "\n" + $0.url }.joined(separator: "\n"))
            } else {
                throw SenseFailure(code: "source_unavailable", message: "The visible browser read did not retain its captured material.")
            }
            retained = .object(document)
        } else { retained = snapshot }
        let view = try await SenseDoor.read(corner: corner, address: url, input: senseInput,
            scope: turn.verifiedSessionID ?? "",
            nativeCorner: visibleBrowser ? .stream(id: "browser") : nil,
            operation: execution.senseOperation(turn: turn),
            raw: { _ in servedRaw }, material: { _, _ in
                .pageSnapshot(retained)
            })
        if !visibleBrowser, let late = view.objectValue, late["failure_code"] == .string("timeout") {
            return SenseDoor.signedRaw(servedRaw, line: "raw view · builtin-chrome · the time given ended before this page's sense could read it")
        }
        return view
    }


    func chromeFollowUpCheck(_ tool: String, surface: String, turn: Turn, enforceAutonomy: Bool? = nil) async -> (stop: String?, refusal: JSONValue?) {
        let envelope = await securityCenter.evaluateTool(
            tool: tool, input: [:], origin: AppActionEnvironment.securityOrigin(turn: turn, surface: surface),
            enforceAutonomy: enforceAutonomy ?? enforceAutonomySecurity, turn: turn)
        do { try await securityCenter.record(envelope) }
        catch {
            let cause = "Trust could not record the follow-up receipt: " + error.localizedDescription
            let instruction = """
                Repair the reported storage failure in experiences/experiences.sqlite, preserving existing details, before reading this tab again; no \
                follow-up ran. \
                Do not repeat an action that already returned.
                """
            return ("browser_follow_up_receipt_failed: " + cause + " " + instruction,
                Self.failure("browser_follow_up_receipt_failed", cause,
                    extra: ["remedy": Repair.remedy(owner: "experiences/experiences.sqlite", nextCall: nil, tap: "Trust", instruction: instruction)]))
        }
        if envelope.decision == .block {
            let cause = envelope.primaryReason
            let instruction = "Ask the user to review this block in Trust; no follow-up ran."
            let stop = "browser_follow_up_blocked: \(cause) \(instruction)"
            return (stop, Self.failure("browser_follow_up_blocked", cause, extra: ["remedy": envelope.remedy
                ?? Repair.why(owner: tool, tap: "Trust", instruction: instruction)]))
        }
        if envelope.requiresApproval {
            let cause = (enforceAutonomy == true ? envelope.reasons.first(where: { $0.kind == .cause })?.sentence : nil)
                ?? envelope.primaryReason
            let instruction = "Call \(tool) explicitly to request approval; no follow-up ran."
            return ("browser_follow_up_approval_required: \(cause) \(instruction)",
                Self.failure("browser_follow_up_approval_required", cause,
                    extra: ["remedy": .object(["kind": .string("request_approval"), "instruction": .string(instruction),
                        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string(ToolNameAliases.appAction(tool) ?? tool)])])])]))
        }
        return (nil, nil)
    }
}
