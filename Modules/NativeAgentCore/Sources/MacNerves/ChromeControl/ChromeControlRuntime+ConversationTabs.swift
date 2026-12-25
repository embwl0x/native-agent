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

    func recordReleasedTab(_ tab: JSONValue) {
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

    public func performInConversation(
        _ effect: ChromeControlEffect, payload: [String: JSONValue], verifiedSessionID: String?,
        turn: Turn, context: MacOperationContext
    ) async throws -> JSONValue {
        if channel != nil, readyChannel == nil { throw await connectionFailure( context: context) }
        let session = verifiedSessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let occupies = effect != .preview
        if occupies, let session, !session.isEmpty {
            guard busyConversations.insert(session).inserted else {
                throw ChromeControlRuntimeError.conversationContext(
                    "Another Chrome action is still running in this conversation. Nothing was sent; wait for its result before continuing.")
            }
        }
        defer { if occupies, let session { busyConversations.remove(session) } }
        refreshGroupTabs()
        var resolved = payload
        let newTab = effect == .navigate && payload["newTab"] == .bool(true)
        if newTab, payload["tabId"] != nil || ["back", "forward"].contains(payload["url"]?.stringValue ?? "") {
            throw ChromeControlRuntimeError.conversationContext("new_tab opens a URL in another background tab; omit tab_id and do not use back/forward.")
        }
        let explicitID: Int64? = if case .int(let id)? = payload["tabId"] { id } else { nil }
        let rememberedID = conversationTabs.current(session)
        let current = explicitID.flatMap { groupTabs[$0] }
            ?? (explicitID == nil && !newTab ? rememberedID.flatMap { groupTabs[$0] } : nil)
        if resolved["tabId"] == nil && !newTab, let current {
            resolved["tabId"] = .int(current.tabID)
        }
        if effect != .navigate, resolved["tabId"] == nil {
            if channel == nil { throw await connectionFailure(context: context) }
            throw ChromeControlRuntimeError.conversationContext(
                "This conversation has no Chrome tab yet. chrome.navigate{url} opens one; later calls reuse it. Nothing was sent.")
        }
        if resolved["expectedUserSequence"] == nil, let current,
            resolved["tabId"] == .int(current.tabID) { resolved["expectedUserSequence"] = current.userSequence }
        let reply: (response: JSONValue, channel: ChromeControlChannel)
        do {
            reply = try await performOnChannel(effect, payload: resolved, turn: turn, context: context)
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
            result["tabSelection"] = .string(explicitID != nil ? "Explicit tab_id."
                : "Default tab: this conversation's remembered tab (tab_id omitted).")
            envelope["result"] = .object(result)
            return .object(envelope)
        }
        return response
    }
}
