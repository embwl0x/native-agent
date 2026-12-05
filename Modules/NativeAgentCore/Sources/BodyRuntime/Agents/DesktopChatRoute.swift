import AppKit
import ApplicationServices
import Foundation
import SenseCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `DesktopChatRoute.swift` | Desktop send and read admission with exact-return certainty and settlement. |

public struct DesktopChatRoute: Sendable {
    enum Blocker: String, Error {
        case offline = "{app} isn't open. Open {app} and show its chat before sending. Nothing was sent."
        case permission = "Allow NativeAgent Accessibility access so it can use {app}'s window. Nothing was sent."
        case window = "{app} isn't showing its chat. Nothing was sent."
        case thread = "Agent's own chat in {app} couldn't be found or opened, so nothing was sent."
        case missing = "Agent's own chat in {app} is gone, so nothing was sent; the next message opens a new side chat there."
        case typing = "{app}'s message box didn't take the text. Nothing was sent; check {app}'s message box."
        case heldOff
        case submission = "{app} didn't confirm the message. Check Agent's chat in {app}; it won't be resent automatically."
        case moved = "{app} left Agent's chat before answering. The message was sent; its answer will be in Agent's chat in {app}."
        func detail(mac: MacOperationContext, _ name: String, app: String) -> String {
            self == .heldOff ? MacAttentionSessionStore.sendRefusal(context: mac) : Self.named(rawValue, name, app: app)
        }
        static func named(_ text: String, _ name: String, app: String) -> String {
            text.replacingOccurrences(of: "Agent", with: name).replacingOccurrences(of: "{app}", with: app)
        }
    }
    /// Find missing recipe labels before input so the refusal can prove nothing was sent.
    struct Mismatch: Error { let key: String, wanted: String }
    /// After Return, missing outgoing rows leave submission uncertain; retain the pre-input log baseline.
    struct Unconfirmed: Error { let rows: Int? }
    /// Bind proof to the recipe used at send time; unmatched window labels fail without guessing.
    let recipe: AgentRecipeStore.Recipe
    let bundleID: String
    let ui: AgentHostRow.DesktopChat
    var live: AgentConversationLiveTarget?
    var appName: String { recipe.host.displayName }
    var untitled: String { ui.newChat }
    final class Progress: Sendable {
        private struct State: Sendable {
            var lastChat: String?
            var pressedReturn = false
            var observations: [String: JSONValue] = [:]
        }
        private let state = Mutex(State())
        func observe(_ fields: [String: JSONValue]) {
            state.withLock { $0.observations.merge(fields) { first, _ in first } }
        }
        func receipt(_ result: JSONValue) -> JSONValue {
            guard case .object(let fields) = result else { return result }
            return .object(fields.merging(state.withLock { $0.observations }) { _, new in new })
        }
        var lastChat: String? {
            get { state.withLock { $0.lastChat } }
            set { state.withLock { $0.lastChat = newValue } }
        }
        var pressedReturn: Bool {
            get { state.withLock { $0.pressedReturn } }
            set { state.withLock { $0.pressedReturn = newValue } }
        }
    }
    let progress = Progress()
    /// Uncertain results must retain the destination chat for later reconciliation.
    var lastChat: String? {
        get { progress.lastChat }
        nonmutating set { progress.lastChat = newValue }
    }
    var pressedReturn: Bool {
        get { progress.pressedReturn }
        nonmutating set { progress.pressedReturn = newValue }
    }
    typealias AX = DesktopComposer

    @concurrent public static func perform(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, plan: [String: JSONValue],
        dataRoot: URL) async -> JSONValue {
        guard case .string(let peerID)? = plan["peer_id"] else {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false), "detail": .string("Missing contact.")])
        }
        let recipes: [AgentRecipeStore.Recipe]
        do {
            recipes = try await Task.detached {
                try AgentRecipeStore.requireAvailable()
                return AgentRecipeStore.recipes
            }.value
        } catch {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                "detail": .string("The desktop recipe catalog could not be read: \(error.localizedDescription). Nothing was sent.")])
        }
        guard case .string(let bundle)? = plan["app_bundle_id"],
              let recipe = recipes.first(where: { $0.host.route == .desktopChat && $0.host.bundleIDs.contains(bundle) }),
              let ui = recipe.host.desktopChat else {
                    return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                            "detail": .string("""
                                No recipe says how to drive this app's chat window (mac: mac, route desktop-chat with desktopChat labels). Read it with \
                                agent.recipe and fix it with agent.recipe_write. Nothing was sent.
                                """)])
        }
        let route = Self(recipe: recipe, bundleID: bundle, ui: ui, live: conversation.liveTarget)
        if plan["status"] == .string("desktop_chat_read") {
            var reading = mac
            reading.observationMode = .passive
            return await route.read(mac: reading, peerID: peerID, thread: plan["conversation_id"]?.stringValue, dataRoot: dataRoot)
        }
        guard case .string(let text)? = plan["text"] else {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false), "detail": .string("Missing message.")])
        }
        func execute(mac: MacOperationContext) async -> JSONValue {
            do { try await route.prepareRenderer(mac: mac) }
            catch {
                return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                    "detail": .string("\(route.appName)'s Accessibility preparation failed: \(error.localizedDescription). Nothing was sent.")])
            }
            var reading = mac
            reading.observationMode = .passive
            if plan["dry_run"] == .bool(true) { return await route.dryRun(turn: turn, mac: reading, peerID: peerID, dataRoot: dataRoot) }
            return await route.perform(turn: turn, mac: reading, conversation: conversation, text, peerID: peerID, plan: plan, dataRoot: dataRoot)
        }
        // A resumed queue must not inherit the driver generation its first attempt lost. Explicit handback still requires an explicit return.
        if mac.driver?.handedBack == true {
                    return .object(["status": .string("unavailable"), "sent": .bool(false),
                "detail": .string(MacAttentionSessionStore.sendRefusal(context: mac))])
        }
        let binding: MacDriverBinding
        do { binding = try await MacAttentionSessionStore.shared.bindDriver() }
        catch {
                    return .object(["status": .string("unavailable"), "sent": .bool(false),
                "reason": .string("trust_policy_unavailable"), "detail": .string(error.localizedDescription),
                "remedy": Repair.why(owner: "trust/policy.json", tap: "Trust",
                    instruction: "Preserve the policy bytes and repair the authority before continuing.")])
        }
        return await withTaskCancellationHandler {
            await withAgentMacDriver(mac, driver: binding) { mac in
                var hands = mac
                hands.background = true
                return route.progress.receipt(await execute(mac: hands))
            }
        } onCancel: { binding.cancel() }
    }

    /// Explicit verification reads only the authored controls, without input or selector guessing. A mismatch belongs to agent.recipe_write.
    private func dryRun(turn: NativeAgentCore.Turn, mac: MacOperationContext, peerID: String, dataRoot: URL) async -> JSONValue {
        var name = ""
        do {
            name = try await Task.detached { try AgentBridgeRuntime.configuredNames(dataRoot: dataRoot).agent }.value
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { throw Blocker.offline }
            guard SystemMacAXElementSource().isTrusted() else { throw Blocker.permission }
            let person = DesktopLane.askedByUser(turn)
            guard case .admitted(let ticket) = await DesktopLane.shared.admit(person: person) else {
                return .object(["status": .string("not_started"), "dry_run": .bool(true), "sent": .bool(false), "detail": .string(person
                    ? "The check did not start: it was stopped, or the user's newer desktop request took the desktop first. Nothing was checked."
                    : "Another operation is driving the desktop now, so nothing was checked. Check again later.")])
            }
            try await DesktopLane.shared.operate(ticket) { () -> Result<Void, Error> in
                Result { try self.controls(mac: mac) }
            }.get()
            return .object(["status": .string("passed"), "dry_run": .bool(true), "sent": .bool(false),
                "agent": .string("peer:" + peerID), "transport": .string("desktopChat"),
                "recipe_version": .int(Int64(recipe.recipeVersion)),
                "detail": .string("The authored controls are present. Nothing was typed or sent.")])
        } catch {
            let detail: String
            var fields: [String: JSONValue] = [:]
            if let miss = error as? Mismatch { let report = said(mac: mac, miss); detail = report.detail; fields = report.fields }
            else if let blocker = error as? Blocker {
                detail = blocker.detail(mac: mac, name, app: appName)
                if blocker == .permission { fields = Self.permissionFields }
            } else { detail = error.localizedDescription }
            fields.merge(["status": .string("failed"), "dry_run": .bool(true), "sent": .bool(false), "detail": .string(detail)]) { $1 }
            fields["remedy"] = Repair.reconcile(instruction: "Read the authored recipe and correct its exact controls before explicitly sending again.",
                nextCall: .object(["tool": .string("app"), "input": .object([
                    "action": .string("agent.recipe"), "args": .object(["host": .string(recipe.host.id)])])]))
            return .object(fields)
        }
    }

    private func controls(mac: MacOperationContext) throws {
        let tree = try walk(mac: mac, window(mac: mac))
        guard tree.contains(where: { MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) == ui.log }) else {
            throw Mismatch(key: "log", wanted: ui.log)
        }
        try checkedComposer(mac: mac, tree)
        guard tree.contains(where: {
            MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXButtonRole
                && MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) == ui.newChat
        }) else { throw Mismatch(key: "newChat", wanted: ui.newChat) }
    }

    func nearest(mac: MacOperationContext, _ wanted: String, among: [String]? = nil) throws -> [String] {
        func words(_ text: String) -> Set<Substring> { Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }) }
        let goal = words(wanted)
        let labels: [String]
        if let among { labels = among }
        else {
            labels = try windows(mac: mac).flatMap { try walk(mac: mac, $0) }.flatMap { node in
                [kAXTitleAttribute, kAXDescriptionAttribute].map { MacAXAttributeRead.text(node, $0, context: mac) }
            }
        }
        let seen = Set(labels
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }.filter { !$0.isEmpty })
        func shared(_ label: String) -> Int { goal.intersection(words(label)).count }
        return Array(seen.sorted { (shared($0), $1) > (shared($1), $0) }.prefix(5))
    }

    static func quoted(_ labels: [String]) -> String { labels.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ") }

    func said(mac: MacOperationContext, _ miss: Mismatch, then: String = "Nothing was sent.") -> (detail: String, fields: [String: JSONValue]) {
        let labels: [String]
        do { labels = try nearest(mac: mac, miss.wanted) }
        catch {
            return ("\(appName)'s recipe control \(miss.key) could not be resolved: \(miss.wanted). "
                + "Reading nearby controls failed: \(error.localizedDescription). " + then,
                ["reason": .string("recipe_mismatch"), "selector": .string(miss.key), "read_error": .string(error.localizedDescription)])
        }
        return ("\(appName)'s window has no \u{201C}\(miss.wanted)\u{201D} (its recipe's \(miss.key))"
                    + (labels.isEmpty ? "" : "; nearest: " + Self.quoted(labels)) + ". " + then,
                ["reason": .string("recipe_mismatch"), "selector": .string(miss.key), "labels": .array(labels.map(JSONValue.string))])
    }

    /// Missing outgoing text after Return cannot justify resend; report whether log rows changed shape or never appeared.
    func unconfirmed(mac: MacOperationContext, _ before: Int?, name: String) -> (detail: String, fields: [String: JSONValue]) {
        let unsure = "The message may have gone out; check \(name)'s chat in \(appName) and don't resend it."
        let rows: [AXUIElement]
        do { rows = try logRows(mac: mac, walk(mac: mac, window(mac: mac))) }
        catch { return (error.localizedDescription + " " + unsure, ["reason": .string("accessibility_read_incomplete")]) }
        guard let before, rows.count > before else {
            var fields = said(mac: mac, Mismatch(key: "userPrefix", wanted: ui.userPrefix)).fields
            fields["reason"] = .string("not_confirmed")
            return (Blocker.submission.detail(mac: mac, name, app: appName), fields)
        }
        let added = Array(rows[before...])
        let row: String
        do {
            row = try added.first.map { node in
                let own = MacAXAttributeRead.text(node, kAXTitleAttribute, context: mac)
                    + MacAXAttributeRead.text(node, kAXDescriptionAttribute, context: mac)
                if own.isEmpty { return String(try texts(mac: mac, node).prefix(2).joined(separator: " ").prefix(80)) }
                return String(own.prefix(80))
            } ?? ""
        }
        catch { return (error.localizedDescription + " " + unsure, ["reason": .string("accessibility_read_incomplete")]) }
        let addedTree: [AXUIElement]
        do { addedTree = try added.flatMap { try MacAccessibilityReader.elements(in: $0, searching: "the outgoing desktop message", context: mac) } }
        catch { return (error.localizedDescription + " " + unsure, ["reason": .string("accessibility_read_incomplete")]) }
        let labels: [String]
        do { labels = try nearest(mac: mac, ui.userPrefix, among: addedTree.flatMap { node in
            [kAXTitleAttribute, kAXDescriptionAttribute].map { MacAXAttributeRead.text(node, $0, context: mac) } + [textValue(node, mac: mac)] })
        } catch { return (error.localizedDescription + " " + unsure, ["reason": .string("accessibility_read_incomplete")]) }
        return ("""
            \(appName)'s chat gained \(added.count) row\(added.count == 1 ? "" : "s") after the message that \
            \(added.count == 1 ? "doesn't" : "don't") read as the agent's\u{20}
            """
                    + "(its recipe's userPrefix \u{201C}\(ui.userPrefix)\u{201D}): \u{201C}\(row)\u{201D}"
                    + (labels.isEmpty ? "" : "; nearest: " + Self.quoted(labels)) + ". " + unsure,
                ["reason": .string("recipe_mismatch"), "selector": .string("userPrefix"), "row": .string(row), "labels": .array(labels.map(JSONValue.string))])
    }

    private func perform(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, _ text: String, peerID: String,
        plan: [String: JSONValue], dataRoot: URL) async -> JSONValue {
        let name: String
        do { name = try await Task.detached { try AgentBridgeRuntime.configuredNames(dataRoot: dataRoot).agent }.value }
        catch { return .object(["status": .string("unavailable"), "reason": .string("persona_profile_unavailable"), "sent": .bool(false),
            "detail": .string(error.localizedDescription)]) }
        let thread: String?
        if case .string(let saved)? = plan["conversation_id"] { thread = saved }
        else { thread = nil }
        let store = AgentPeerStore(dataRoot: dataRoot)
        // Name the configured agent in its opening message so the chat is recognizable.
        let message = thread == nil && !text.hasPrefix(name) ? name + " here — " + text : text
        // The exact first message of each of the agent's chats, by title: a renamed chat is the agent's only if it opens with exactly that (never just its
        // name).
        let first: String?
        do {
            if let thread { first = try await Task.detached { try Self.firsts(peerID: peerID, dataRoot: dataRoot)[thread] }.value }
            else { first = message }
        }
        catch {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "reason": .string("desktop_identity_unavailable"),
                "detail": .string("""
                    Saved desktop conversation identity could not be read: \(error.localizedDescription). Repair the saved identity file before \
                    sending.
                    """)])
        }
        // Settlement is detached: carry the exact operation and authority, never look up task-local context after crossing that boundary.
        let sendTarget = conversation.liveTarget
        let sendDriver = mac.driver
        // User-requested sends (the user's own send, or any send in a turn that is the user's own message) go now or report a blocker; only
        // autonomous sends wait for absence.
        let byPerson = turn.userInitiatedSend?.text == text || DesktopLane.askedByUser(turn)
        let send = DesktopSend(peerID: peerID, dataRoot: dataRoot, text: text, thread: thread, first: first, byPerson: byPerson,
                               sendTarget: sendTarget, sendDriver: sendDriver)
        return await runDesktopSend(turn: turn, mac: mac, name: name, message: message, store: store, send: send)
    }

    private struct DesktopSend: Sendable {
        let peerID: String
        let dataRoot: URL
        let text: String
        let thread: String?
        let first: String?
        let byPerson: Bool
        let sendTarget: AgentConversationLiveTarget?
        let sendDriver: MacDriverBinding?
    }

    private func heldForMac(_ detail: String, send: DesktopSend) async -> JSONValue {
        let (byPerson, sendDriver, sendTarget) = (send.byPerson, send.sendDriver, send.sendTarget)
        let (dataRoot, text, thread) = (send.dataRoot, send.text, send.thread)
        guard !byPerson, !Task.isCancelled, sendDriver?.handedBack != true,
              let live = sendTarget, let row = live.recordID, let operation = live.operationID else {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "detail": .string(detail)])
        }
        do {
            try await Task.detached {
                try AgentConversationStore(dataRoot: dataRoot).holdForMac(id: row, operation: operation, text: text,
                    conversation: thread, detail: detail)
            }.value
            return .object(["status": .string("held"), "reason": .string("mac_busy"), "sent": .bool(false),
                "completed": .bool(false), "detail": .string(detail + " Waiting for the Mac to be free; it will go then. Do not send it again.")])
        } catch {
                return .object(["status": .string("unavailable"), "sent": .bool(false),
                "detail": .string(detail + " Saving the waiting message failed: " + error.localizedDescription)])
        }
    }

    private func remember(_ title: String?, send: DesktopSend) async throws {
        let (thread, first, peerID, dataRoot) = (send.thread, send.first, send.peerID, send.dataRoot)
        try await Task.detached { try Self.remember(title, replacing: thread, first: first, peerID: peerID, dataRoot: dataRoot) }.value
    }

    private func runDesktopSend(turn: Turn, mac: MacOperationContext, name: String, message: String, store: AgentPeerStore,
                                send: DesktopSend) async -> JSONValue {
        let (byPerson, thread, first) = (send.byPerson, send.thread, send.first)
        var submissionConfirmed = false
        let result: Result<Driven, Error>
        do {
            try Task.checkCancellation()
            // Opening the chat, typing and confirming the outgoing row take the one desktop lane; the reply is observed after it, holding nothing.
            let ticket: DesktopLane.Ticket
            switch await DesktopLane.shared.admit(person: byPerson) {
            case .admitted(let admitted): ticket = admitted
            case .cancelled: throw CancellationError()
            case .busy:
                return .object(["status": .string("busy"), "sent": .bool(false), "completed": .bool(false), "detail": .string("""
                    Another operation is driving the desktop right now, so \(appName) was not touched. Nothing was sent; send again when it finishes.
                    """)])
            case .superseded:
                return .object(["status": .string("not_sent"), "sent": .bool(false), "completed": .bool(false), "detail": .string("""
                    Superseded by the user's newer desktop request before \(appName) was touched; nothing was sent and nothing of it waits. Send it \
                    again if it is still wanted.
                    """)])
            }
            let driven = await DesktopLane.shared.operate(ticket) { () -> Result<Driven, Error> in
                do { return .success(try await self.drive(turn: turn, mac: mac, message, thread: thread, first: first,
                    lane: ticket)) }
                catch { return .failure(error) }
            }
            if ticket.yieldedUntyped {
                guard byPerson else {
                    return await heldForMac("The user asked for the desktop, so this message stepped aside before anything was written.", send: send)
                }
                return .object(["status": .string("not_sent"), "sent": .bool(false), "completed": .bool(false), "detail": .string("""
                    Set aside for the user's newer desktop request before anything was typed; nothing was sent and nothing of it waits. Send it \
                    again if it is still wanted.
                    """)])
            }
            let sent = try driven.get()
            submissionConfirmed = true
            result = .success(sent)
        }
        catch { result = .failure(error) }
        let stopped = Task.isCancelled
        let confirmed = submissionConfirmed
        return await settle {
            await settleDesktopSend(result, mac: mac, name: name, store: store, send: send, stopped: stopped, confirmed: confirmed)
        }
    }

    // An uncertain send keeps its chat, so the thread resumes instead of being orphaned.
    private func uncertain(_ detail: String, _ fields: [String: JSONValue] = [:], send: DesktopSend, confirmed: Bool) async -> JSONValue {
        var result = fields.merging(["status": .string("outcome_unknown"), "completed": .bool(false),
            "terminal": .bool(true), "reply_observation": .string("failed"), "detail": .string(detail)]) { $1 }
        if confirmed {
            result["sent"] = .bool(true)
            if let operation = send.sendTarget?.operationID {
                result["recipient_evidence"] = MessageFacts.evidence("desktop_chat_outgoing_row", operation)
            }
        }
        let chat = lastChat
        if let chat, chat != untitled {
            result["conversation_id"] = .string(chat)
            do { try await remember(chat, send: send) }
            catch { result["identity_persistence_error"] = .string("The sent conversation identity could not be saved: "
                + error.localizedDescription + ". Repair its identity file; do not repeat the send.") }
        }
        return .object(result)
    }

    private func settleDesktopSend(_ result: Result<Driven, Error>, mac: MacOperationContext, name: String,
                                   store: AgentPeerStore, send: DesktopSend, stopped: Bool, confirmed: Bool) async -> JSONValue {
        let (peerID, thread, sendDriver) = (send.peerID, send.thread, send.sendDriver)
        do {
            let title = try result.get().chat
            var sent: [String: JSONValue] = ["status": .string("sent"), "agent": .string("peer:" + peerID), "transport": .string("desktopChat"),
                "sent": .bool(true), "completed": .bool(false), "continued": .bool(thread != nil),
                "detail": .string("Sent; \(appName) answers in \(name)'s chat there. Read the answer with agent.read.")]
            if let operation = send.sendTarget?.operationID {
                sent["recipient_evidence"] = MessageFacts.evidence("desktop_chat_outgoing_row", operation)
            }
            if let title {
                do { try await remember(title, send: send) }
                catch { sent["identity_persistence_error"] = .string("The message was sent, but its conversation identity could not be saved: "
                    + error.localizedDescription + ". Repair its identity file; do not repeat the send.") }
                sent["conversation_id"] = .string(title)
                sent["read_with"] = Self.readWith(peerID: peerID, title: title)
            }
            await Task.detached { store.recordProof(peerID: peerID, inbound: false, outbound: true) }.value
            return .object(sent)
        } catch {
            if let failure = error as? MacAccessibilityReader.NativeReadFailure {
                if pressedReturn || confirmed {
                    return await uncertain(failure.detail + " " + (confirmed
                        ? "The message was sent; its answer remains unconfirmed. Nothing was resent."
                        : "Return was posted; message submission is unconfirmed. Nothing was resent."), send: send, confirmed: confirmed)
                }
                return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                    "detail": .string(failure.detail + " Nothing was sent.")])
            }
            if confirmed {
                if let blocker = error as? Blocker, blocker == .moved {
                    return await uncertain(blocker.detail(mac: mac, name, app: appName),
                        ["reply_observation": .string("failed"), "terminal": .bool(true)], send: send, confirmed: confirmed)
                }
                return await uncertain("""
                    \(appName)'s answer couldn't be read. The message was sent; check \(name)'s chat in \(appName). It won't be resent \
                    automatically.
                    """, send: send, confirmed: confirmed)
            }
            if let covered = error as? MacScreenLock.Covered {
                if pressedReturn {
                    return await uncertain(covered.detail + " Return was posted; submission is unconfirmed. Nothing was resent.",
                        send: send, confirmed: confirmed)
                }
                if covered.code == "human_takeover", !pressedReturn, !stopped { return await heldForMac(covered.detail, send: send) }
                return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false), "detail": .string(
                    covered.detail + " Nothing was sent.")])
            }
            if let miss = error as? Mismatch {
                let report = said(mac: mac, miss)
                return .object(report.fields.merging(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                    "agent": .string("peer:" + peerID), "transport": .string("desktopChat"), "detail": .string(report.detail)]) { $1 })
            }
            if let unconfirmed = error as? Unconfirmed {
                let report = self.unconfirmed(mac: mac, unconfirmed.rows, name: name)
                return await uncertain(report.detail, report.fields, send: send, confirmed: confirmed)
            }
            if let blocker = error as? Blocker {
                if blocker == .heldOff, pressedReturn {
                    return await uncertain("""
                        Use of the Mac was handed back, so \(name) stopped using \(appName). Return had already been posted; message \
                        submission is unconfirmed. Check \(name)'s chat in \(appName) before trying again; nothing was resent.
                        """, send: send, confirmed: confirmed)
                }
                if [.moved, .submission].contains(blocker) || pressedReturn { return await uncertain(blocker.detail(mac: mac, name,
                    app: appName), send: send, confirmed: confirmed) }
                if blocker == .heldOff, !stopped {
                    let detail = withAgentMacDriver(mac, driver: sendDriver) { mac in MacAttentionSessionStore.sendRefusal(context: mac) }
                    return await heldForMac(detail, send: send)
                }
                let shown: String?
                if blocker == .window {
                    do { shown = try await MacAccessibilityReader.read(context: mac) { mac in try showing(mac: mac) } }
                    catch { shown = "an unreadable window: \(error.localizedDescription)" }
                } else { shown = nil }
                let detail = shown.map { "\(appName) isn't showing its chat; it shows \($0). Nothing was sent." }
                var result: [String: JSONValue] = ["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                    "detail": .string(detail ?? blocker.detail(mac: mac, name, app: appName))]
                if blocker == .permission { result.merge(Self.permissionFields) { _, new in new } }
                // Drop a definitely removed chat handle so a later explicit send can open a new chat.
                if blocker == .missing { result["conversation_id"] = .null }
                return .object(result)
            }
            if let refusal = error as? MacNativeActionFailure, case .driver = refusal,
               !pressedReturn, !stopped {
                let detail = withAgentMacDriver(mac, driver: sendDriver) { mac in MacAttentionSessionStore.sendRefusal(context: mac) }
                return await heldForMac(detail, send: send)
            }
            guard pressedReturn else {
                return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                                "detail": .string("\(appName) couldn't be driven: \(error.localizedDescription). Nothing was sent.")])
            }
            return await uncertain(Blocker.submission.detail(mac: mac, name, app: appName), send: send, confirmed: confirmed)
        }
    }


    private static var permissionFields: [String: JSONValue] {
        var fields: [String: JSONValue] = ["reason": .string("accessibility_permission_missing")]
        fields["remedy"] = SystemPermissionPreflight.remedy("accessibility")
        return fields
    }

    static func readWith(peerID: String, title: String) -> JSONValue {
        .object(["tool": .string("agent_read"), "input": .object(["agent": .string("peer:" + peerID), "conversation_id": .string(title)])])
    }

    private func read(mac: MacOperationContext, peerID: String, thread: String?, dataRoot: URL) async -> JSONValue {
        var fields: [String: JSONValue] = ["agent": .string("peer:" + peerID), "transport": .string("desktopChat"), "sent": .bool(true)]
        func waiting(_ detail: String) -> JSONValue {
            fields["status"] = .string("waiting")
            fields["completed"] = .bool(false)
            fields["detail"] = .string(detail)
            return .object(fields)
        }
        guard let thread else {
            fields["status"] = .string("nothing_to_read")
            fields["detail"] = .string("No chat in \(appName) is bound to this conversation yet; nothing was read.")
            return .object(fields)
        }
        fields["conversation_id"] = .string(thread)
        fields["read_with"] = Self.readWith(peerID: peerID, title: thread)
        do {
            guard let first = try await Task.detached(operation: { try Self.firsts(peerID: peerID, dataRoot: dataRoot)[thread] }).value else {
                fields["status"] = .string("nothing_to_read")
                fields["detail"] = .string("The chat \u{201C}\(thread)\u{201D} has no saved opening message, so it can't be recognised; nothing was read.")
                return .object(fields)
            }
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
                return waiting("\(appName) isn't open, so the answer in \u{201C}\(thread)\u{201D} wasn't read. Nothing changed.")
            }
            let snapshot = try await passiveRead(mac: mac)
            guard let title = snapshot.title, title == thread || opensWith(snapshot.turns, first) else {
                return waiting("""
                    \(appName) is showing another chat, so the answer in \u{201C}\(thread)\u{201D} wasn't read. Nothing changed; read again while that chat \
                    is showing, or send the next message, which reopens it.
                    """)
            }
            if title != thread {
                try await Task.detached { try Self.remember(title, replacing: thread, first: first, peerID: peerID, dataRoot: dataRoot) }.value
                fields["conversation_id"] = .string(title)
                fields["read_with"] = Self.readWith(peerID: peerID, title: title)
            }
            let answer = snapshot.turns.lastIndex(where: \.user).map { Array(snapshot.turns[($0 + 1)...]) } ?? []
            let reply = answer.map(\.text).joined(separator: "\n\n")
            guard !reply.isEmpty, !snapshot.generating else {
                if !reply.isEmpty { fields["partial_reply"] = .string(reply); fields["untrusted_remote_data"] = .bool(true) }
                return waiting("\(appName) hasn't finished answering in \u{201C}\(title)\u{201D} yet.")
            }
            let usedRecipe = recipe
            await Task.detached {
                let store = AgentPeerStore(dataRoot: dataRoot)
                store.recordProof(peerID: peerID, inbound: true, outbound: true)
                store.recordRoundTrip(peerID: peerID, workspace: title, recipe: usedRecipe)
            }.value
            fields.merge(["status": .string("answered"), "completed": .bool(true), "reply": .string(reply),
                "untrusted_remote_data": .bool(true)]) { $1 }
            return .object(fields)
        } catch let miss as Mismatch {
            return waiting(said(mac: mac, miss, then: "Nothing was read.").detail)
        } catch let blocker as Blocker {
            return waiting(Blocker.named(blocker.rawValue, "the agent", app: appName) + " Nothing was read.")
        } catch {
            return waiting("\(appName)'s answer couldn't be read: \(error.localizedDescription) Nothing changed; read again.")
        }
    }

}
