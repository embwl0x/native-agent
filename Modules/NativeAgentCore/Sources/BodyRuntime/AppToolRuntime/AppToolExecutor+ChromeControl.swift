import Foundation
import NativeAgentShared
import CoreGraphics
import ImageIO
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import CoreFoundation
// Blueprint: | `AppToolExecutor+ChromeControl.swift` | Checked Chrome control and motor receipts |

extension AppToolExecutor {
    public static func runChromeControlTool(
        actionId: String,
        input: [String: JSONValue],
        chrome: @Sendable () -> ChromeControlRuntime,
        motorActionObserver: @Sendable (MotorActionReadModel) async -> Void, turn: Turn, context: MacOperationContext, execution: AppActionExecution
    ) async throws -> JSONValue {
        if actionId == "browser.chrome_select" {
            guard case .array(let values)? = input["values"],
                  values.allSatisfy({ if case .string = $0 { return true }; return false }) else {
                return .object([
                    "ok": .bool(false), "error": .string("invalid_values"),
                    "reason": .string("values must be an array of strings; no selection was dispatched."),
                ])
            }
        }
        let explicitClose = actionId == "browser.chrome_close_tab"
        let effect: ChromeControlEffect
        var payload: [String: JSONValue]
        do {
            (effect, payload) = try chromeControlRequest(actionId: actionId, input: input)
        } catch {
            guard explicitClose, case .object(var failure) = ChatToolOutcome.failure(error: error, tool: actionId) else { throw error }
            failure["effects"] = .string("none")
            failure["provenance"] = .string("raw view · Chrome explicit tab ownership control; no page was served")
            return .object(failure)
        }
        do {
            if turn.screenPreview != nil, effect == .look || effect == .snapshot {
                payload["screenPreviewMaxWidth"] = .int(Int64(MacScreenPreviewFrame.maxWidth))
            }
            let response = try await chrome().performInConversation(
                effect, payload: payload, verifiedSessionID: turn.verifiedSessionID, turn: turn, context: context)
            guard case .object(let object) = response,
                  let result = object["result"] else { throw ChromeControlRuntimeError.invalidResponse }
            if effect == .look {
                return try await chromeReadResult(result, actionId: actionId, imageSink: execution.localImageSink, turn: turn)
            }
            if effect == .snapshot, case .object(let capture) = result {
                let mode: JSONValue? = if case .object(let reading)? = capture["reading"] { reading["mode"] } else { nil }
                if capture["format"] == .string("jpeg") || mode == .string("none") {
                    return try await chromeReadResult(result, actionId: actionId, imageSink: execution.localImageSink, turn: turn)
                }
            }
            if let model = chromeReceiptMotorActionReadModel(result) {
                await motorActionObserver(model)
            }
            if effect == .navigate {
                await NativeChromeNews.shared.opened(result, chrome: chrome(), context: context)
            }
            if explicitClose {
                return SenseDoor.signedRaw(result, line: "raw view · Chrome explicit tab ownership control; no page was served")
            }
            return result
        } catch {
            if explicitClose, case .object(var failure) = ChatToolOutcome.failure(error: error, tool: actionId) {
                failure["provenance"] = .string("raw view · Chrome explicit tab ownership control; no page was served")
                return .object(failure)
            }
            // A page read can fail after dispatch without changing the page.
            guard effect == .snapshot || effect == .look || effect == .wait else { throw error }
            if case ChromeControlRuntimeError.outcomeUnknown = error { throw error }
            guard case .object(var failure) = ChatToolOutcome.failure(error: error, tool: actionId) else { throw error }
            failure["effects"] = .string("none")
            failure["provenance"] = .string("raw view · Chrome native messaging read reply; no page was served")
            return effect == .look
                ? SenseDoor.signedRaw(.object(failure), line: "raw view · builtin-chrome · no picture was served")
                : .object(failure)
        }
    }

    private static func chromeReadResult(_ result: JSONValue, actionId: String, imageSink: LocalToolImage.Sink?, turn: Turn) async throws -> JSONValue {
        if case .object(let capture) = result, case .object(let reading)? = capture["reading"], reading["mode"] == .string("none") {
            guard case .int(let tab)? = capture["tabId"], tab >= 0, reading["domAccessible"] == .bool(false),
                  case .string(let reason)? = reading["reason"], case .string(let url)? = capture["url"],
                  case .string(let title)? = capture["title"] else { throw ChromeControlRuntimeError.invalidResponse }
            let line = [title, url, reason].filter { !$0.isEmpty }.map(ChromePageText.safe).joined(separator: " — ")
            return SenseDoor.signedRaw(.object(["ok": .bool(true), "status": .string("completed"),
                "tool": .string(actionId), "read_mode": .string("none"), "reading": .object(reading),
                "rendering": capture["rendering"] ?? .null,
                "navigationReadReturnedMs": capture["navigationReadReturnedMs"] ?? .null,
                "text": .string(line), "url": .string(url), "title": .string(title), "tab_id": .int(tab),
                "user_sequence": capture["userSequence"] ?? .null, "effect": .string("read"), "read_only": .bool(true)]),
                line: "raw view · builtin-chrome · internal page has no reader")
        }
        guard case .object(let capture) = result,
              case .int(let tab)? = capture["tabId"], tab >= 0,
              capture["format"] == .string("jpeg"),
              case .string(let base64)? = capture["data"],
              let data = Data(base64Encoded: base64) else { throw ChromeControlRuntimeError.invalidResponse }
        let name = "chrome-tab-\(tab)-\(NativeTimestampFormat.plainZulu(Date())).jpg"
        let delivered = VerifiedImageRead.deliver(data: data, name: name, sink: imageSink, readText: nil)
        guard case .object(var fields) = delivered else { throw ChromeControlRuntimeError.invalidResponse }
        fields["tool"] = .string(actionId)
        fields["read_mode"] = .string("picture")
        fields["reading"] = capture["reading"]
        fields["rendering"] = capture["rendering"]
        fields["navigationReadReturnedMs"] = capture["navigationReadReturnedMs"]
        fields["cleanupError"] = capture["cleanupError"]
        fields["effect"] = .string("read")
        fields["read_only"] = .bool(true)
        fields["tab_id"] = .int(tab)
        fields["url"] = capture["url"]
        fields["title"] = capture["title"]
        fields["user_sequence"] = capture["userSequence"]
        if case .object(let document)? = capture["document"], document["kind"] == .string("pdf") {
            fields["document"] = .object(document)
            fields["text"] = ChromePageText.project(result, turn: turn).text.map(JSONValue.string)
            fields["chrome_view_verified"] = .bool(fields["status"] == .string("ok"))
        }
        if fields["status"] == .string("ok"), fields["image_pixels"] == .bool(true) {
            if let reason = capture["reading"]?.objectValue?["reason"]?.stringValue,
               let note = fields["note"]?.stringValue {
                fields["note"] = .string(reason + " " + note)
            }
        } else if fields["status"] == .string("ok") {
            fields["note"] = .string("""
                Verified capture metadata only; this call has no image slot. To see the pixels, use chrome.look or chrome.snapshot from a turn.
                """)
        }
        if let publish = turn.screenPreview {
            // Only geometry crosses beside the original JPEG. Paint a local copy before resizing or publication.
            let image: CGImage?
            if let geometry = capture["geometry"], geometry.objectValue != nil,
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                image = MacScreenPreviewFrame.previewImage(from: decoded, painting: geometry)
            } else { image = nil }
            var caption = MacScreenPreviewCaption.browser(activity: actionId == "browser.chrome_snapshot" ? "Reading" : "Looking",
                title: capture["title"]?.scalarText, url: capture["url"]?.scalarText)
            if image == nil { caption += " — preview unavailable: no masked copy of the returned picture" }
            await publish(MacScreenPreviewUpdate(image: image,
                caption: caption,
                at: Date(), replacesImage: true))
        }
        return SenseDoor.signedRaw(.object(fields), line: "raw view · builtin-chrome · owned tab picture")
    }

    /// Empty optional strings mean omission at the provider boundary, not an override of extension routing.
    public static func chromeControlRequest(
        actionId: String,
        input: [String: JSONValue]
    ) throws -> (ChromeControlEffect, [String: JSONValue]) {
        let effect: ChromeControlEffect
        var payload: [String: JSONValue] = [:]
        func string(_ key: String) -> String? {
            // Visible row numbers are resolved from the served page before this boundary. A bare number is never an internal node identity.
            return input[key]?.scalarText
        }
        switch actionId {
        case "browser.chrome_media":
            effect = .media
            payload["operation"] = input["operation"]
            if let seconds = input["seconds"], seconds != .null { payload["seconds"] = seconds }
        case "browser.chrome_close_tab":
            effect = .closeTab
        case "browser.chrome_navigate":
            effect = .navigate
            payload["url"] = .string(string("url") ?? "")
            if let newTab = input["new_tab"], newTab != .null { payload["newTab"] = newTab }
        case "browser.chrome_snapshot":
            effect = .snapshot
            payload["navigationStartedAtMs"] = input["__chrome_navigation_started_at_ms"]
            if let document = string("__chrome_document_id") { payload["expectedDocumentId"] = .string(document) }
            if let url = string("__chrome_page_url") { payload["expectedURL"] = .string(url) }
            // The extension protocol owns bounds/defaults for every read.
            if let value = ToolArguments.integerArgument(input["max_nodes"]) { payload["maxNodes"] = .int(Int64(value)) }
            if let value = ToolArguments.integerArgument(input["max_text_chars"]) { payload["maxTextChars"] = .int(Int64(value)) }
            if let value = string("find") { payload["find"] = .string(value) }
            if let value = string("scope") { payload["scope"] = .string(value) }
            if let value = string("more") {
                guard case .object(let cursor) = try JSONValue.parse(Data(value.utf8)) else {
                    throw SenseFailure(code: "invalid_address", message: "Chrome more must be the supplied page-position continuation.")
                }
                payload["readCursor"] = .object(cursor)
                if payload["tabId"] == nil { payload["tabId"] = cursor["tabId"] }
            }
        case "browser.chrome_look":
            effect = .look
        case "browser.chrome_click":
            effect = .click
        case "browser.chrome_fill":
            effect = .fill
            payload["value"] = .string(string("value") ?? "")
        case "browser.chrome_type":
            effect = .type
            payload["text"] = .string(string("text") ?? "")
            if let value = ToolArguments.integerArgument(input["delay_ms"]) { payload["delayMs"] = .int(Int64(value)) }
        case "browser.chrome_select":
            effect = .select
            guard case .array(let values)? = input["values"],
                  values.allSatisfy({ if case .string = $0 { return true }; return false }) else {
                throw ChromeControlRuntimeError.invalidResponse
            }
            payload["values"] = .array(values)
        case "browser.chrome_keypress":
            effect = .keypress
            payload["key"] = .string(string("key") ?? "")
        case "browser.chrome_set_checked":
            effect = .setChecked
            payload["checked"] = .bool(inputBool(input["checked"]))
        case "browser.chrome_double_click":
            effect = .doubleClick
        case "browser.chrome_drag":
            effect = .drag
            payload["targetNodeId"] = .string(string("target_node_id") ?? "")
        case "browser.chrome_wait":
            effect = .wait
            payload["condition"] = .string(string("condition") ?? "")
            if let value = string("snapshot_id") { payload["snapshotId"] = .string(value) }
            if let value = string("node_id") { payload["nodeId"] = .string(value) }
            if let value = string("state") { payload["state"] = .string(value) }
            if let value = ToolArguments.integerArgument(input["timeout_ms"]) { payload["timeoutMs"] = .int(Int64(min(max(value, 100), 10_000))) }
            if let value = ToolArguments.integerArgument(input["settle_ms"]) { payload["settleMs"] = .int(Int64(min(max(value, 0), 2_000))) }
        case "browser.chrome_scroll":
            effect = .scroll
            payload = [
                "deltaX": .int(Int64(ToolArguments.integerArgument(input["delta_x"]) ?? 0)),
                "deltaY": .int(Int64(ToolArguments.integerArgument(input["delta_y"]) ?? 0)),
            ]
            // Some provider calls serialize absent optional strings as an empty pair. Normalize only that pair; never discard a partial target.
            let snapshotID = string("snapshot_id")
            let targetID = string("target_node_id")
            if !(snapshotID ?? "").isEmpty || !(targetID ?? "").isEmpty {
                if let snapshotID { payload["snapshotId"] = .string(snapshotID) }
                if let targetID { payload["targetNodeId"] = .string(targetID) }
            }
        default:
            throw ChromeControlRuntimeError.invalidResponse
        }
        if effect.rawValue.hasPrefix("page.element.") {
            payload["snapshotId"] = .string(string("snapshot_id") ?? "")
            payload["nodeId"] = .string(string("node_id") ?? "")
        }
        if let supplied = input["tab_id"], supplied != .null {
            guard case .int(let id) = supplied, id >= 0 else {
                throw SenseFailure(code: "invalid_tab", message: "tab_id must be the integer tab number from chrome.status. Nothing was sent.")
            }
            payload["tabId"] = .int(id)
        }
        // Missing proof may bind to this chat's observation; supplied proof stays exact.
        if let sequence = input["expected_user_sequence"], sequence != .null {
            payload["expectedUserSequence"] = sequence
        }
        return (effect, payload)
    }

    /// Keep the exact domainState: collapsing partial completion into success/failure would erase receipt evidence.
    public static func chromeReceiptMotorActionReadModel(_ result: JSONValue) -> MotorActionReadModel? {
        guard case .object(let payload) = result,
              case .object(let receipt)? = payload["receipt"],
              case .string(let actionIdentity)? = receipt["id"],
              !actionIdentity.isEmpty,
              case .string(let outcome)? = receipt["outcome"] else { return nil }
        // Use MacControlOperationStore.motorPhase: refused is blocked; unknown is waitingExternal because unknown events are discarded.
        let phase: MotorActionPhase
        switch outcome {
        case "succeeded": phase = .succeeded
        case "refused": phase = .blocked
        default: phase = .waitingExternal
        }
        let verification: MotorVerificationState
        switch receipt["verification"] {
        case .string("verified"): verification = .satisfied
        // Page acknowledgement leaves verification pending until the effect is observed.
        case .string("page_acknowledged"): verification = .pending
        case .string("not_verified"):
            // An unsettled deadline leaves navigation verification pending, not negatively verified.
            verification = outcome == "not_settled" ? .pending : .unverified
        default: verification = .unknown
        }
        let expectedNextEvidence: String
        switch receipt["retry"] {
        case .string("never_automatic"):
            expectedNextEvidence = "A human look at the page. This outcome is unknown and must "
                + "never be retried automatically."
        case .string("fresh_snapshot_then_remaining_text_only"):
            expectedNextEvidence = "A fresh Chrome snapshot, then only the characters that did "
                + "not land."
        default:
            expectedNextEvidence = "A fresh Chrome snapshot; node ids from the old one are stale."
        }
        var updatedAt: String?
        if case .string(let completedAt)? = receipt["completedAt"] { updatedAt = completedAt }
        return MotorActionReadModel(
            domain: "chrome_control",
            // Cognitive events require a 64-character digest; hash the raw UUID so the factory can admit the receipt.
            actionIdentity: CausalTransitionEvidence.opaqueIdentity(actionIdentity),
            phase: phase,
            domainState: outcome,
            verification: verification,
            expectedNextEvidence: expectedNextEvidence,
            updatedAt: updatedAt
        )
    }

    static func inputBool(_ raw: JSONValue?) -> Bool {
        switch raw?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "y": return true
        case "n": return false
        default: return ConnectorInputValue.bool(raw, default: false)
        }
    }
}
