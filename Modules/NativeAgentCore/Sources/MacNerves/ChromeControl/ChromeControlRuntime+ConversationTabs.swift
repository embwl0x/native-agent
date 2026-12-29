import Foundation
import PersistenceCore
import NativeAgentCore
import Darwin
import NativeAgentChromeRelayCore
// Blueprint: | `ChromeControlRuntime+ConversationTabs.swift` | `ChromeControlRuntime`, `ChromeTabTaken`; The tab an action of a conversation runs in, which actions move that conversation, release evidence and the user taking a tab. |

public struct ChromeTabTaken: NotificationCenter.AsyncMessage {
    public typealias Subject = ChromeControlRuntime

    public let tabID: Int64
    public let reason: String
    public let host: String?
    public let at: String

    init?(tabID: Int64, released row: [String: JSONValue]) {
        guard case .string(let reason)? = row["reason"], case .string(let at)? = row["at"],
              ["tab_active", "tab_activated"].contains(reason) || reason.hasPrefix("user_") else { return nil }
        self.tabID = tabID
        self.reason = reason
        self.at = at
        if case .string(let url)? = row["url"] { host = URL(string: url)?.host?.lowercased() } else { host = nil }
    }
}

extension ChromeControlRuntime {
    package struct BodyTabsChanged: NotificationCenter.AsyncMessage {
        package typealias Subject = ChromeControlRuntime
    }

    private func refreshGroupTabs() {
        guard let rows = readyChannel?.tabs() else { return }
        groupTabs = rows
        conversationTabs.forget { rows[$0] == nil }
        for id in captureErrors.keys where rows[id] == nil { captureErrors.removeValue(forKey: id) }
    }

    func recordReleasedTab(_ tab: JSONValue, installation: UUID) {
        guard channel?.installation == installation else { return }
        if case .object(let row) = tab, case .int(let id)? = row["tabId"] {
            conversationTabs.forget(id)
            if let taken = ChromeTabTaken(tabID: id, released: row) {
                NotificationCenter.default.post(taken)
            }
        }
        releasedTabs.append(tab)
        if releasedTabs.count > 8 { releasedTabs.removeFirst(releasedTabs.count - 8) }
    }

    package func wallIsPast(_ id: String) -> Bool { standingWalls.map { !$0.contains(id) } ?? false }

    public func conversationTabStatus(_ verifiedSessionID: String?) async -> [String: JSONValue] {
        refreshGroupTabs()
        let current = conversationTabs.current(verifiedSessionID).flatMap { groupTabs[$0]?.tabID }
        let tabs = groupTabs.keys.sorted().compactMap { id -> JSONValue? in
            guard let tab = groupTabs[id] else { return nil }
            return .object(["tab_id": .int(id), "title": tab.title.map(JSONValue.string) ?? .null,
                "url": tab.url.map(JSONValue.string) ?? .null, "current": .bool(id == current),
                "audible": tab.audible, "mutedInfo": tab.mutedInfo,
                "last_capture_error": captureErrors[id] ?? .null])
        }
        var result: [String: JSONValue] = ["tabs": .array(tabs), "extension_connected": .bool(readyChannel != nil),
            "released": .array(releasedTabs), "released_note": .string("tabs that were the agent's and why they stopped being the agent's")]
        if let failure = conversationTabs.storageError { result["tab_memory_error"] = .string(failure) }
        return result
    }

    private struct TabTarget: Sendable {
        let id: Int64
        let tab: ChromeConversationTab?
        let pid: pid_t?
        let birth: UInt64?
        let installation: UUID?
    }

    public func performInConversation(
        _ effect: ChromeControlEffect, payload: [String: JSONValue], verifiedSessionID: String?,
        turn: Turn, context: MacOperationContext
    ) async throws -> JSONValue {
        let session = verifiedSessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let occupies = effect != .preview
        if occupies, let session, !session.isEmpty {
            guard busyConversations.insert(session).inserted else {
                throw ChromeControlRuntimeError.conversationContext(
                    "Another Chrome action is still running in this conversation. Nothing was sent; wait for its result before continuing.")
            }
        }
        defer { if occupies, let session { busyConversations.remove(session) } }
        let newTab = effect == .navigate && payload["newTab"] == .bool(true)
        if newTab, payload["tabId"] != nil || ["back", "forward"].contains(payload["url"]?.stringValue ?? "") {
            throw ChromeControlRuntimeError.conversationContext("new_tab opens a URL in another background tab; omit tab_id and do not use back/forward.")
        }
        refreshGroupTabs()
        let explicitID: Int64? = if case .int(let id)? = payload["tabId"] { id } else { nil }
        let target = (explicitID ?? (newTab ? nil : conversationTabs.current(session))).map {
            TabTarget(id: $0, tab: groupTabs[$0], pid: connectedBrowserPID, birth: browserBirth, installation: channel?.installation)
        }
        if context.driver == nil {
            let binding = try await MacAttentionSessionStore.shared.bindDriver()
            return try await withTaskCancellationHandler {
                try await context.holding(\.driver, binding) { context in
                    try await performBound(effect, payload: payload, target: target, session: session, turn: turn, context: context)
                }
            } onCancel: { binding.cancel() }
        }
        return try await performBound(effect, payload: payload, target: target, session: session, turn: turn, context: context)
    }

    private func performBound(_ effect: ChromeControlEffect, payload: [String: JSONValue], target: TabTarget?,
                              session: String?, turn: Turn, context: MacOperationContext) async throws -> JSONValue {
        let connection = try await attachedChannel(acting: effect.actsOnPage, context: context)
        var resolved = payload
        if let target {
            resolved["tabId"] = .int(target.id)
            if resolved["expectedUserSequence"] == nil { resolved["expectedUserSequence"] = target.tab?.userSequence }
        } else if effect != .navigate {
            throw ChromeControlRuntimeError.conversationContext(
                "This conversation has no Chrome tab yet. chrome.navigate{url} opens one; later calls reuse it. Nothing was sent.")
        }
        let reply: (response: JSONValue, channel: ChromeControlChannel)
        do {
            do {
                reply = try await send(effect, payload: resolved, target: target, on: connection, turn: turn, context: context)
            } catch is ChromeControlChannel.NotSent {
                let replacement = try await attachedChannel(acting: effect.actsOnPage, context: context)
                reply = try await send(effect, payload: resolved, target: target, on: replacement, turn: turn, context: context)
            }
        } catch let error as ChromeControlChannel.NotSent {
            throw ToolFailureError(error.localizedDescription, effects: .none, owner: "Chrome extension")
        } catch ChromeControlRuntimeError.disconnected where attaching || channel !== connection && channel != nil {
            throw ToolFailureError("The Chrome connection changed before I received the reply.", effects: .none, owner: "Chrome extension")
        } catch ChromeControlRuntimeError.outcomeUnknown(let action, let reason, _) where attaching || channel !== connection && channel != nil {
            throw ChromeControlRuntimeError.outcomeUnknown(action: action, reason: reason)
        } catch ChromeControlRuntimeError.extensionRejected(let code, let message) where code == "tab_not_owned" {
            if case .int(let id)? = resolved["tabId"] { conversationTabs.forget(id) }
            throw ChromeControlRuntimeError.extensionRejected(code: code, message: message)
        }
        let (response, respondingChannel) = reply
        if effect != .preview, channel === respondingChannel,
           case .object(let envelope) = response, case .object(let result)? = envelope["result"] {
            if case .object(let error)? = result["error"], error["code"] == .string("tab_not_owned"),
               case .int(let id)? = resolved["tabId"] { conversationTabs.forget(id) }
            if effect == .closeTab, result["tabClosed"] == .bool(true), case .int(let id)? = resolved["tabId"] { conversationTabs.forget(id) }
            refreshGroupTabs()
            if channel === respondingChannel, effect.movesConversation,
               result["outcome"] == .string("succeeded") || (effect == .navigate && result["outcome"] == .string("timed_out")),
               case .int(let id)? = result["tabId"], groupTabs[id] != nil, let session, !session.isEmpty {
                conversationTabs.select(id, session: session)
            }
        }
        if effect == .media || effect == .closeTab, case .object(var envelope) = response,
           case .object(var result)? = envelope["result"] {
            result["tabSelection"] = .string(payload["tabId"] != nil ? "Explicit tab_id."
                : "Default tab: this conversation's remembered tab (tab_id omitted).")
            envelope["result"] = .object(result)
            return .object(envelope)
        }
        return response
    }

    private func send(_ effect: ChromeControlEffect, payload: [String: JSONValue], target: TabTarget?, on connection: ChromeControlChannel,
                      turn: Turn, context: MacOperationContext) async throws -> (JSONValue, ChromeControlChannel) {
        if effect.requiresEffectTimeAuthorization { try await authorizeEffect(origin: turn.chromeOrigin, turn: turn) }
        try Task.checkCancellation()
        guard !context.expired else { throw context.cancellationError }
        guard channel === connection, !attaching, let tabs = connection.tabs() else { throw ChromeControlChannel.NotSent() }
        if let target {
            guard let prior = target.tab, let tab = tabs[target.id],
                  tab.userSequence == prior.userSequence, tab.userSequence == payload["expectedUserSequence"],
                  tab.groupID == prior.groupID,
                  target.installation == connection.installation ||
                    (target.birth != nil && target.birth == browserBirth && target.pid == connectedBrowserPID && (prior.groupID ?? -1) >= 0) else {
                throw ChromeControlRuntimeError.conversationContext("I could not verify the same Chrome tab. Nothing was sent. Read the page again.")
            }
        }
        return (try await connection.request(action: effect, payload: payload, context: context), connection)
    }
}
