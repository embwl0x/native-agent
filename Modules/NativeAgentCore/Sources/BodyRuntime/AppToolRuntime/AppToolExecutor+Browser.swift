import Synchronization
import Foundation
import NativeAgentShared
import CoreGraphics
import ImageIO
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import CoreFoundation
// Blueprint: | `AppToolExecutor+Browser.swift` | Browser calls and transient preview |

extension AppToolExecutor {
    private static let chromePageActions: Set<String> = [
        "browser.chrome_navigate", "browser.chrome_click", "browser.chrome_fill", "browser.chrome_type",
        "browser.chrome_select", "browser.chrome_keypress", "browser.chrome_set_checked",
        "browser.chrome_double_click", "browser.chrome_drag", "browser.chrome_scroll", "browser.chrome_wait",
    ]

    public func runBrowserTool(actionId: String, input: [String: JSONValue], surface: String, turn: Turn,
        execution: AppActionExecution) async throws -> JSONValue {
        // One preview after the whole door call, including form batches and navigation/readback.
        // Inventory, setup, history and dry runs do not publish. Close publishes its receipt, without capture.
        let previews = turn.screenPreview != nil && !Self.inputBool(input["dry_run"])
            && (Self.chromePageActions.contains(actionId)
                || ["browser.chrome_snapshot", "browser.chrome_look", "browser.chrome_media", "browser.chrome_close_tab"].contains(actionId))
        let preview = previews ? ChromeScreenPreviewCall() : nil
        do {
            let result = try await runBrowserToolCall(actionId: actionId, input: input, surface: surface, turn: turn,
                execution: execution, preview: preview)
            preview?.didReturn(result)
            if let preview { await publishChromeScreenPreview(preview, actionId: actionId, surface: surface, turn: turn, execution: execution) }
            return result
        } catch {
            if let preview { await publishChromeScreenPreview(preview, actionId: actionId, surface: surface, turn: turn, execution: execution) }
            throw error
        }
    }

    private func runBrowserToolCall(actionId: String, input: [String: JSONValue], surface: String, turn: Turn,
        execution: AppActionExecution, preview: ChromeScreenPreviewCall?) async throws -> JSONValue {
        let dryRun = Self.inputBool(input["dry_run"])
        let fields: ChromeFields?
        if ["browser.chrome_fill", "browser.chrome_navigate"].contains(actionId) { fields = try Self.chromeFields(input) }
        else { fields = nil }
        // Keys keep their advertised observed-row contract all the way to Chrome's trusted input owner; no key is rewritten as another action.
        let origin = AppActionEnvironment.securityOrigin(turn: turn, surface: surface)
        let direct = !dryRun && execution.lookSource != "app"
        let opened = direct && ["browser.open_url", "browser.navigate"].contains(actionId)
        let visibleRead = opened || (!dryRun && ["browser.read_text", "browser.read_links"].contains(actionId))
            ? RetainedBrowserRead() : nil
        var readExecution = execution
        readExecution.retainBrowserRead = visibleRead.map { retained in
            { @Sendable capture in retained.remember(capture) }
        }
        let invocation = readExecution
        var previewTurn = turn.with(\.chromeOrigin, origin)
        if let preview {
            // Keep the pane's own masked copy until the complete door call settles.
            previewTurn.screenPreview = { update in preview.rememberPicture(update) }
        }
        let browserTurn = previewTurn
        func run(_ id: String, _ input: [String: JSONValue]) async throws -> JSONValue {
            preview?.willRun(input)
            let result = try await browserActionRunner(id, dryRun, input, browserTurn, invocation)
            preview?.didRun(result)
            return result
        }
        var input = input
        if actionId == "browser.chrome_snapshot", let more = input["more"]?.scalarText, more.hasPrefix("site:") {
            let scope = turn.verifiedSessionID ?? ""
            let grown = SenseDoorViews.shared.latest.reversed().first {
                $0.scope == scope && $0.record.language != .native && $0.page.more == more
                    && (input["tab_id"] == nil || $0.readInput["tab_id"] == input["tab_id"])
            }
            if let grown, let current = try await SensesHub.shared.registry?.sense(for: grown.page.corner),
               current.id == grown.record.id, current.version == grown.record.version, current.status == .on {
                input = grown.readInput.filter { !$0.key.hasPrefix("__") && !["raw", "wrong", "why"].contains($0.key) }
                    .merging(input) { _, supplied in supplied }
                let saved = try SenseNativePages.chromeContinuationArguments(more, scope: scope, tab: Self.chromeTabID(input["tab_id"]))
                input.merge(saved) { _, stored in stored }
                input["__sense_address"] = .string(more)
            } else {
                let saved = try SenseNativePages.chromeContinuationArguments(more, scope: scope, tab: Self.chromeTabID(input["tab_id"]))
                input.merge(saved) { _, stored in stored }
            }
        }
        // Resolve labels, missing snapshot ids and field options only from this tab's last served page.
        if let refusal = resolveChromeTarget(actionId, &input, turn: turn, execution: execution) { return refusal }
        if !dryRun, let fields {
            return try await runChromeFieldsCall(actionId: actionId, input: input, fields: fields, direct: direct, surface: surface, turn: turn,
                run: run)
        }
        let lastRead = ChromePageMirror.page(tab: Self.chromeTabID(input["tab_id"]), dataRoot: securityCenter.dataRoot, session: turn.verifiedSessionID)
        let before = actionId == "browser.chrome_keypress"
            ? lastRead.flatMap { $0.snapshotID == input["snapshot_id"]?.scalarText ? $0 : nil }
            : actionId == "browser.chrome_scroll" ? lastRead : nil
        // A stale click refuses as the extension said ("the page changed"): a fresh node matched only by role and label is not the same control.
        let result = try await run(actionId, input)
        let projection = ChromePageText.project(result, turn: turn)
        mirrorChromePage(result, projection: projection, turn: turn, closedBy: actionId)
        guard case .object(var obj) = result else {
            return result
        }
        if let mode = obj["read_mode"]?.scalarText, ["picture", "none"].contains(mode) { return result }
        if direct, actionId == "browser.chrome_snapshot", let page = projection.text {
            return try await browserSenseRead(snapshot: result, raw: .string(page), input: input, projection: projection, turn: turn, execution: execution)
        }
        // A refused wait watched nothing, so it answers as it was refused.
        if direct, Self.chromePageActions.contains(actionId),
           actionId != "browser.chrome_wait" || obj["outcome"] != .string("refused"),
           case .object(let receipt)? = obj["receipt"], case .int(let tab)? = receipt["tabId"] {
            let click = actionId == "browser.chrome_click" || actionId == "browser.chrome_double_click"
            let readsNavigation = click || actionId == "browser.chrome_navigate"
            let fresh = await freshChromePage(after: actionId, tab: tab,
                sequence: receipt["userSequence"], input: input, surface: surface,
                navigationDocument: readsNavigation ? obj["documentId"] : nil,
                navigationURL: readsNavigation ? obj["url"] : nil,
                navigationTimingOrigin: actionId == "browser.chrome_navigate" ? receipt["timings"]?.objectValue?["startedAtMs"] : nil,
                scrollCursor: actionId == "browser.chrome_scroll" ? obj["readCursor"] : nil, turn: turn, run: run)
            obj = Self.chromeNavigationReadTiming(obj, snapshot: fresh.snapshot)
            var page = fresh.text
            if actionId == "browser.chrome_scroll", let before {
                // Text already read is not proof that the viewport stayed the same. The page compares the exact scrolled viewport during this read, including
                // any load after the action's reply.
                let viewportChanged: Bool?
                if case .object(let snapshot)? = fresh.snapshot,
                   case .object(let reading)? = snapshot["reading"],
                   case .bool(let changed)? = reading["viewportChanged"] {
                    viewportChanged = changed
                } else {
                    viewportChanged = nil
                }
                page = Self.onlyNewRows(page, before: before.text, viewportChanged: viewportChanged).text
            }
            let displayed: JSONValue
            if case .object(let read)? = fresh.snapshot, let mode = read["read_mode"]?.scalarText, ["picture", "none"].contains(mode) {
                displayed = .object(read)
            } else if let snapshot = fresh.snapshot {
                displayed = try await browserSenseRead(snapshot: snapshot, raw: .string(page), input: input, projection: fresh.projection, turn: turn,
                    execution: execution)
            } else {
                displayed = SenseDoor.signedRaw(.string(page), line: "raw view · builtin-chrome · action readback unavailable")
            }
            if obj["outcome"] == .string("succeeded") {
                if click {
                    let verb = actionId == "browser.chrome_click" ? "Click" : "Double click"
                    let qualifiers = obj["transitionQualifiers"]?.arrayValue
                    let redirects = qualifiers?.compactMap(\.stringValue).filter { $0 == "client_redirect" || $0 == "server_redirect" } ?? []
                    if !redirects.isEmpty {
                        obj["readback_note"] = .string("\(verb) was followed by a redirect (\(redirects.joined(separator: ", "))).")
                    } else if obj["targetChanged"] == .bool(true) {
                        obj["readback_note"] = .string("\(verb) changed the target control.")
                    } else if qualifiers != nil, case .string? = obj["documentId"], case .string? = obj["url"] {
                        obj["readback_note"] = .string("Chrome committed a navigation after the \(verb.lowercased()).")
                    } else {
                        obj["readback_note"] = .string("\(verb.lowercased()) unverified: the page acknowledged it. Check before repeating it.")
                    }
                } else if actionId == "browser.chrome_keypress", let before, Self.chromePageUnchanged(before: before.text, after: page) {
                    // The read is the main content in view: a cart count or toast elsewhere may have changed, so never an invitation to repeat.
                    obj["readback_note"] = .string("keypress unverified: it reached the page but nothing in the part read moved or changed; "
                        + "it may have acted elsewhere, so check before repeating it. To move down the page, call browser.chrome_scroll{delta_y}.")
                } else {
                    obj["readback_note"] = .string(Self.chromeReceiptLine(actionId, obj))
                }
            }
            // An attached page already supplies fresh-read recovery, so stale snapshot guidance must be removed.
            if !page.hasPrefix("No page attached"), !page.hasPrefix("The fresh page could not"),
               case .object(var receipt)? = obj["receipt"], receipt["retry"] == .string("fresh_snapshot_required") {
                receipt.removeValue(forKey: "retry"); obj["receipt"] = .object(receipt)
            }
            obj["page"] = displayed
        }
        obj["tool"] = .string(actionId)
        obj["provider_alias"] = .string(Self.providerAlias(for: actionId))
        obj["surface"] = .string(surface)
        if opened, !Task.isCancelled, var capture = visibleRead?.capture, let text = capture.text,
           let final = try? BrowserActionRoutes.ValidBrowserURL(capture.nav.url) {
            let admission = await chromeFollowUpCheck("browser.read_text", surface: surface, turn: turn)
            if let stop = admission.stop { obj["readback_note"] = .string(stop) }
            else if !Task.isCancelled {
                capture.url = final.url
                let redacted = NativeAppSecretRedactor.redactText(text)
                let page: JSONValue = .object(["url": .string(final.url.absoluteString), "text": .string(String(redacted.prefix(3_000))),
                    "textChars": .int(Int64(text.count)), "truncated": .bool(redacted.count > 3_000)])
                do {
                    let view = try await browserSenseRead(snapshot: page, raw: page, input: [:],
                        actionID: "browser.read_text", visibleCapture: capture, turn: turn, execution: execution)
                    if !Task.isCancelled {
                        if view.objectValue?["ok"] == .bool(false) { obj["readback_note"] = view.objectValue?["error"] ?? .string("The page text was not read.") }
                        else { obj["page"] = view }
                    }
                } catch { obj["readback_note"] = .string(error.localizedDescription) }
            }
        }
        if !dryRun, ["browser.read_text", "browser.read_links"].contains(actionId) {
            return try await browserSenseRead(snapshot: result, raw: .object(obj), input: input,
                actionID: actionId, visibleCapture: visibleRead?.capture, turn: turn, execution: execution)
        }
        if !dryRun, actionId == "browser.chrome_snapshot" {
            return try await browserSenseRead(snapshot: result, raw: .object(obj), input: input, projection: projection, turn: turn, execution: execution)
        }
        return .object(obj)
    }

    /// The preview reply stays here: no file, receipt, sense, image sink or tool result receives its bytes.
    private func publishChromeScreenPreview(_ call: ChromeScreenPreviewCall, actionId: String, surface: String,
        turn: Turn, execution: AppActionExecution) async {
        guard call.attempted, let publish = turn.screenPreview else { return }
        if actionId == "browser.chrome_close_tab" {
            let result = call.result?.objectValue
            let caption = MacScreenPreviewCaption.browser(activity: result?["tabClosed"] == .bool(true) ? "Closed" : "Close not confirmed for",
                title: result?["title"]?.scalarText, url: result?["url"]?.scalarText)
            await publish(MacScreenPreviewUpdate(image: nil, caption: caption, at: Date(), replacesImage: true))
            return
        }
        if let picture = call.picture {
            await publish(picture)
            return
        }
        let activity: String
        switch actionId {
        case "browser.chrome_navigate": activity = "Navigation"
        case "browser.chrome_snapshot": activity = "Reading"
        case "browser.chrome_look": activity = "Looking"
        case "browser.chrome_wait": activity = "Waiting"
        case "browser.chrome_fill", "browser.chrome_type": activity = "Editing"
        case "browser.chrome_select": activity = "Selecting"
        case "browser.chrome_keypress": activity = "Keyboard action"
        case "browser.chrome_set_checked": activity = "Checkbox action"
        case "browser.chrome_double_click": activity = "Double click"
        case "browser.chrome_drag": activity = "Drag"
        case "browser.chrome_scroll": activity = "Scrolling"
        case "browser.chrome_media": activity = "Media action"
        default: activity = "Click"
        }
        var image: CGImage?
        var readText = call.readText
        let read = call.result?.objectValue
        var caption = MacScreenPreviewCaption.browser(activity: activity, title: read?["title"]?.scalarText, url: read?["url"]?.scalarText)
        do {
            guard let tab = call.tabID else { throw ChromeControlRuntimeError.conversationContext("No worked tab was identified.") }
            let reply = try await chrome().performInConversation(.preview,
                payload: ["tabId": .int(tab), "maxWidth": .int(Int64(MacScreenPreviewFrame.maxWidth)), "hasReadText": .bool(readText != nil)],
                verifiedSessionID: turn.verifiedSessionID,
                turn: turn.with(\.chromeOrigin, AppActionEnvironment.securityOrigin(turn: turn, surface: surface)),
                context: execution.macOperation(dataRoot: securityCenter.dataRoot))
            guard case .object(let envelope) = reply, case .object(let frame)? = envelope["result"],
                  frame["tabId"] == .int(tab), let state = frame["state"]?.scalarText else {
                throw ChromeControlRuntimeError.invalidResponse
            }
            if state == "unavailable" { readText = nil }
            // The shared caption redactor handles titles; typed values and URL query strings never enter this line.
            if state == "frame" || readText == nil {
                caption = MacScreenPreviewCaption.browser(activity: activity, title: frame["title"]?.scalarText, url: frame["url"]?.scalarText)
            }
            if state == "frame" {
                guard frame["format"] == .string("jpeg"), let encoded = frame["data"]?.scalarText,
                      encoded.utf8.count <= 900_000, let data = Data(base64Encoded: encoded),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      decoded.width <= MacScreenPreviewFrame.maxWidth,
                      let resized = MacScreenPreviewFrame.previewImage(from: decoded) else {
                    throw ChromeControlRuntimeError.invalidResponse
                }
                image = resized
            } else {
                guard state == "background" || state == "unavailable", let reason = frame["reason"]?.scalarText, !reason.isEmpty else {
                    throw ChromeControlRuntimeError.invalidResponse
                }
                caption += " — " + reason
            }
        } catch {
            caption += " — " + MacScreenPreviewCaption.unavailable(error.localizedDescription)
        }
        await publish(MacScreenPreviewUpdate(image: image, caption: caption, at: Date(), replacesImage: true, readText: readText))
    }
}

/// One invocation owns one capture; task-local delivery cannot mix concurrent reads or borrow evidence from a previous tab or disposable artifact path.
private final class RetainedBrowserRead: Sendable {
    private let value = Mutex<BrowserVisibleCapture?>(nil)
    var capture: BrowserVisibleCapture? { value.withLock { $0 } }
    func remember(_ capture: BrowserVisibleCapture) { value.withLock { $0 = capture } }
}

private final class ChromeScreenPreviewCall: Sendable {
    private struct State {
        var started = false
        var tab: Int64?
        var returnedPicture: MacScreenPreviewUpdate?
        var settledResult: JSONValue?
        var returnedReadText: String?
    }
    private let state = Mutex(State())
    var attempted: Bool { state.withLock { $0.started } }
    var tabID: Int64? { state.withLock { $0.tab } }
    var picture: MacScreenPreviewUpdate? { state.withLock { $0.returnedPicture } }
    var result: JSONValue? { state.withLock { $0.settledResult } }
    var readText: String? { state.withLock { $0.returnedReadText } }

    /// Use the actual served view (including a site's sense and action readback), never a new DOM read.
    func didReturn(_ result: JSONValue) {
        let page = result.objectValue?["page"] ?? result
        let text: String?
        if case .string(let value) = page { text = value }
        else { text = page.objectValue?["sense_page"]?.scalarText ?? page.objectValue?["text"]?.scalarText }
        let bounded = text.flatMap { MacScreenPreviewReadText.screenful(NativeAppSecretRedactor.redactText($0)) }
        state.withLock { $0.returnedReadText = bounded }
    }

    func rememberPicture(_ update: MacScreenPreviewUpdate) {
        state.withLock { $0.returnedPicture = update }
    }

    func willRun(_ input: [String: JSONValue]) {
        state.withLock { state in
            state.started = true
            state.returnedPicture = nil
            state.settledResult = nil
            if case .int(let id)? = input["tab_id"] { state.tab = id }
        }
    }

    func didRun(_ result: JSONValue) {
        state.withLock { $0.settledResult = result }
        guard case .object(let fields) = result else { return }
        let receipt = fields["receipt"]?.objectValue
        if case .int(let id)? = fields["tabId"] ?? fields["tab_id"] ?? receipt?["tabId"] {
            state.withLock { $0.tab = id }
        }
    }
}
