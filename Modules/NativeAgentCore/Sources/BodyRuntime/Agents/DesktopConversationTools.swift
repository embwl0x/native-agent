import AppKit
import CoreFoundation
import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import MacNerves
import PersistenceCore
import ApplicationServices
import NativeAgentShared
import Synchronization
// Blueprint: | `DesktopConversationTools.swift` | Verified desktop courier tool dispatch and send evidence. |

/// Request-scoped evidence fence over the transport's own verbs (screen, go, read, its result pages and act); every call still enters the app's file, Trust and
/// Mac Control gates. No other execution door is offered or dispatched.
package actor DesktopConversationTools: ToolDispatchClient {
    let mac: MacOperationContext
    let inner: SwiftToolDispatcher
    let execution: AppActionExecution
    private let scene = SwiftToolDispatcherFourVerbLiveScene()
    let bundle: String
    let label: String
    let message: String
    let lane: DesktopLane.Ticket?
    let frontmostBundle: @Sendable () async -> String?
    private var calls = 0
    private var typed = false
    private var submitted = false
    private var selectionSucceeded = false
    /// Exact outgoing transcript occurrences before submission, when the app has a native reader. Missing evidence permits sending, never confirmation.
    private var baseline: Int?
    private var observed = ""
    private var goReport = ""
    private var stage = "opening the app"
    private var problem = ""

    init(mac: MacOperationContext, inner: SwiftToolDispatcher, execution: AppActionExecution, bundle: String, label: String, message: String,
         lane: DesktopLane.Ticket? = nil, frontmostBundle: @escaping @Sendable () async -> String? = {
             await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
         }) {
        self.execution = execution
        self.mac = mac; self.inner = inner; self.bundle = bundle; self.label = label; self.message = message
        self.lane = lane; self.frontmostBundle = frontmostBundle
    }
    package func preApprovalRefusal(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String) async -> JSONValue? {
        return nil
    }

    package func listAvailableTools(turn: Turn?, surface: String) async throws -> [String] {
        try await listAvailableToolSchemas(turn: turn, surface: surface).map(\.name)
    }
    enum Operation: Equatable, Sendable { case screen, go, read, resultPage, act }
    private static let offered = Set(ActionCatalog.catalog.ordered.filter { $0.courier != nil }.map(\.schema.name))
    package func listAvailableToolSchemas(turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        try await inner.listAvailableToolSchemas(named: Self.offered, turn: turn, surface: surface).filter { Self.offered.contains($0.name) }
    }
    private nonisolated func perform(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
                         invocation: ChatToolInvocation) async throws -> JSONValue {
        try await inner.withToolArguments(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface) { input, invocation in
            try await MacAppActGate.withAdmission(origin: .currentTurn(turn: turn, surface: surface), dataRoot: inner.dataRoot,
                turn: turn, context: invocation.macContext(dataRoot: inner.dataRoot)) { turn, context in
                let scoped = ChatToolSessionInjection.apply(turn: turn, toolName: tool, input: input)
                return ChatToolOutcome.normalizedFailure(try await inner.dispatchAdmitted(turn: turn, invocation: invocation.serving(mac: context),
                    tool: tool, input: scoped, surface: surface), tool: tool, throughAppDoor: invocation.appDoor != nil)
            }
        }
    }

    package func dispatch(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        throw refusal("The courier command has no admission.")
    }

    package func executeAdmitted(_ admission: consuming SecurityToolAdmission, invocation: ChatToolInvocation) async throws -> JSONValue {
        let (tool, input, surface, turn) = (admission.tool, admission.input, admission.surface, admission.turn)
        var mac = self.mac
        if let deadline = invocation.waitDeadline {
            mac.deadline = mac.deadline.map { min($0, deadline) } ?? deadline
        }
        var invocation = invocation.serving(mac: mac)
        invocation[MacCallScene.self] = scene
        invocation[CallExecution.self] = execution
        guard let operation = ActionCatalog.catalog.tools[tool]?.courier else {
            throw refusal("This courier only offers its scoped screen, go, read, result paging and act operations. That call did not run.")
        }
        calls += 1
        guard calls <= 24 else { throw refusal("Desktop conversation call budget exceeded.") }
        var args = input.filter { $0.value != .null }
        var typing = false, submitting = false, selecting = false
        switch operation {
        case .screen:
            args["app"] = .string(bundle); args["pixels"] = .bool(false)
        case .go:
            selectionSucceeded = false
            if await frontmostBundle() != bundle {
                // Use the app name because go interprets dotted bundle IDs as web addresses.
                let appName = await MainActor.run {
                    NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName
                        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)?.deletingPathExtension().lastPathComponent
                }
                let went = try await perform(tool: "go", input: ["name": .string(appName ?? bundle)], surface: surface, turn: turn,
                    invocation: invocation)
                goReport = String(flatten(went).prefix(300))
            }
            guard await frontmostBundle() == bundle else { throw refusal("The exact target app could not be brought forward. \(goReport)") }
            stage = "selecting the conversation"
            // MacFourVerbs' destination wording compares display names. Verify the bundle identity ourselves, then return a fresh scoped read.
            let screen = try await perform(tool: "screen", input: ["app": .string(bundle), "pixels": .bool(false)], surface: surface, turn: turn,
                invocation: invocation)
            observed = String(flatten(screen).prefix(120_000))
            return screen
        case .read, .resultPage, .act:
            let front = await frontmostBundle()
            guard front == bundle else { throw refusal("The target app is no longer in front; no action performed.") }
            if operation == .read {
                guard args["path"] == nil || args["path"] == .string("") else { throw refusal("This route only reads the on-screen conversation, not files.") }
                args = [:]
            } else if operation == .resultPage {
            } else {
                // Act can omit its target only after the foreground app is pinned and verified.
                args.removeValue(forKey: "app")
                let target = JSONValue.stringOrEmpty(args["target"])
                // Interpret press as a key only for key names, matching MacControl’s own parser.
                let verb = JSONValue.stringOrEmpty(args["verb"]) == "press" ? (["return", "enter"].contains(target.lowercased()) ? "key" : "click") : JSONValue.stringOrEmpty(args["verb"])
                for key in ["holding", "to", "to_app"] where args[key] == .string("") { args.removeValue(forKey: key) }
                for key in ["seconds", "interval"] where args[key] == .int(0) || args[key] == .double(0) { args.removeValue(forKey: key) }
                if args["repeat"] == .int(1) { args.removeValue(forKey: "repeat") }
                if args["button"] == .string("auto") { args.removeValue(forKey: "button") }
                guard Set(args.keys).isSubset(of: ["verb", "target", "text", "direction", "scroll_amount", "session_id",
                    "__session_id"]) else { throw refusal("Unsupported desktop action fields.") }
                if submitted {
                    return .object([
                        "ok": .bool(true), "status": .string("already_submitted"),
                        "sent": .bool(false), "automatic_resend": .bool(false),
                        "text": .string(
                            "Submission was already attempted. No additional action was performed. Use read with {} to verify the outgoing message."),
                        "next_action": .object(["tool": .string("read"), "input": .object([:])]),
                    ])
                }
                switch verb {
                case "type":
                    guard !typed, JSONValue.stringOrEmpty(args["text"]) == message else { throw refusal("Only the exact requested message may be typed once.") }
                    guard selectionSucceeded, let composer = try await Self.verifiedComposerTarget(mac: mac, bundle: bundle, label: label, content: "") else {
                        throw refusal("The exact conversation and an empty message box could not be verified. Nothing was typed.")
                    }
                    args["target"] = .string(composer)
                    // These keys run to their end; the user's operation already taking the desktop stops the send here, untyped.
                    try lane?.beginKeys()
                    typed = true // before dispatch: uncertain attempts are never replayed
                    stage = "typing the message"; typing = true
                case "key":
                    guard typed, ["return", "enter"].contains(target.lowercased()) else { throw refusal("Only one message submission key is permitted.") }
                    guard try await Self.verifiedComposerTarget(mac: mac, bundle: bundle, label: label, content: message) != nil else {
                        throw refusal("The conversation or composed message changed. Submission stopped.")
                    }
                    baseline = try await DesktopChatRoute.outgoingOccurrences(mac: mac, message, bundle: bundle, label: label)
                    // Between typing and Return the desktop may yield (the text stays in the box and the receipt says so); Return itself runs to its end.
                    try lane?.beginKeys()
                    submitted = true; stage = "verifying the sent message"; submitting = true
                case "click":
                    if typed {
                        guard ["send", "send message"].contains(target.lowercased()) else { throw refusal(
                            "Only the send control may be clicked after composing.") }
                        guard try await Self.verifiedComposerTarget(mac: mac, bundle: bundle, label: label, content: message) != nil else {
                            throw refusal("The conversation or composed message changed. Submission stopped.")
                        }
                        baseline = try await DesktopChatRoute.outgoingOccurrences(mac: mac, message, bundle: bundle, label: label)
                        try lane?.beginKeys()
                        submitted = true; stage = "verifying the sent message"; submitting = true
                    } else {
                        let decorated = target.hasPrefix(label + ", ") && observed.contains(target)
                        guard target == label || decorated else { throw refusal("Navigation may only select the exact saved conversation.") }
                        selectionSucceeded = false; selecting = true
                    }
                case "scroll": break
                default: throw refusal("This operation is outside desktop conversation scope.")
                }
            }
        }
        if submitting { observed = "" }
        let response: JSONValue
        // The atomic step the user's request may wait for is this keystroke dispatch, never the model turn around it.
        defer { if typing || submitting { lane?.endKeys() } }
        do { response = try await perform(tool: tool, input: args, surface: surface, turn: turn, invocation: invocation) }
        catch { problem = String(error.localizedDescription.prefix(240)); throw error }
        if [.screen, .read, .resultPage].contains(operation) {
            observed = String(flatten(response).prefix(120_000))
        }
        if selecting, case .object(let reply) = response, reply["ok"] == .bool(true) {
            selectionSucceeded = true
        }
        if case .object(let reply) = response, reply["ok"] == .bool(false) {
            if case .string(let text)? = reply["text"] { problem = String(text.prefix { $0 != "\n" }.prefix(240)) }
            // A refusal that touched nothing permits another typing attempt without duplicating text.
            if typing, case .object(let detail)? = reply["detail"],
               case .string(let code)? = detail["error"],
               ["no_match", "ambiguous", "target_disabled", "front_window_changed", "owner_changed_apps"].contains(code) {
                typed = false; stage = "selecting the conversation"
            }
        }
        return response
    }

    @concurrent private static func verifiedComposerTarget(mac: MacOperationContext, bundle: String, label: String,
        content: String) async throws -> String? {
        try MacAccessibilityReader.withReadBudget(context: mac) { mac in try verifiedComposerTargetRead(mac: mac, bundle: bundle, label: label,
            content: content) }
    }
    private static func verifiedComposerTargetRead(mac: MacOperationContext, bundle: String, label: String, content: String) throws -> String? {
        let source = SystemMacAXElementSource()
        guard source.isTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == bundle else { return nil }
        let windows = try source.nativeWindows(pid: app.processIdentifier, context: mac)
        guard let root = source.nativeApplication(pid: app.processIdentifier, context: mac),
              let focused = MacAXAttributeRead.copyElement(root, kAXFocusedWindowAttribute, context: mac),
              let window = windows.first(where: { CFEqual(focused, $0) }) else { return nil }
        let tree = try MacAccessibilityReader.elements(in: window, searching: "the exact desktop conversation and composer", context: mac) {
            MacAXAttributeRead.text($0, kAXSubroleAttribute, context: mac) != "AXApplicationLog"
        }
        func named(_ node: AXUIElement) -> Bool {
            MacAXAttributeRead.text(node, kAXTitleAttribute, context: mac) == label || MacAXAttributeRead.text(node, kAXDescriptionAttribute,
                context: mac) == label
        }
        guard !tree.contains(where: { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXSheetRole || MacAXAttributeRead.text($0,
            kAXSubroleAttribute, context: mac) == kAXDialogSubrole }),
              named(window) || tree.contains(where: {
                  named($0) && (MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == "AXHeading"
                      || MacAXAttributeRead.copyRaw($0, kAXSelectedAttribute, context: mac) as? Bool == true)
              }) else { return nil }
        let boxes = tree.filter {
            [kAXTextAreaRole, kAXTextFieldRole].contains(MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac))
                && MacAXAttributeRead.text($0, kAXSubroleAttribute, context: mac) != kAXSearchFieldSubrole
                && MacAXAttributeRead.copyRaw($0, kAXEnabledAttribute, context: mac) as? Bool == true
        }
        guard boxes.count == 1 else { return nil }
        let value = try DesktopComposer.composerValue(mac: mac, boxes[0])
        guard
              value.trimmingCharacters(in: .whitespacesAndNewlines) == content.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return MacAXAttributeRead.text(boxes[0], kAXRoleAttribute, context: mac) == kAXTextAreaRole ? "text area" : "text"
    }
    /// Native outgoing rows may prove delivery; replies still arrive through the authenticated inbound door.
    func project(answer: [String: JSONValue], agent: String, operation: String?) async -> JSONValue {
        if submitted, let baseline {
            do {
                if let count = try await DesktopChatRoute.outgoingOccurrences(mac: mac, message, bundle: bundle, label: label), count > baseline {
                    return DesktopAgentConversationRoute.delivered(agent, operation: operation)
                }
            } catch { problem = "Outgoing transcript read failed: \(error.localizedDescription)" }
        } else if submitted {
            problem = "No native outgoing-transcript baseline was available; delivery is unconfirmed."
        }
        let note = String(JSONValue.stringOrEmpty(answer["detail"]).prefix(300))
        let why = [problem, note.isEmpty ? "" : "operator: " + note].filter { !$0.isEmpty }.joined(separator: " ")
        return stopped(agent, why: why)
    }
    func stopped(_ agent: String, why: String) -> JSONValue {
        DesktopAgentConversationRoute.stopped(agent, app: "the app", stage: stage, typed: typed, submitted: submitted,
                                              why: why.isEmpty ? problem : why)
    }
    private func flatten(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): text
        case .array(let values): values.map(flatten).joined(separator: "\n")
        case .object(let values): values.values.map(flatten).joined(separator: "\n")
        default: ""
        }
    }
    private func refusal(_ reason: String) -> NSError {
        problem = reason
        return NSError(domain: "DesktopConversation", code: 403, userInfo: [NSLocalizedDescriptionKey: reason])
    }
}
