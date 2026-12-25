import AppKit
import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ConnectorFace+Telegram.swift` | Connectors' Telegram, one row: its standing in one line with the act its present step needs (token, allow the sender, check again), who may reach the agent (allowed with Remove, turned away with Allow; a change that moves who can answer approvals asks first and names them, a group says everyone in it), mention, voice, and the bot token with its card and Disconnect; its records are one folded timeline; the Telegram verbs no other verb runs run here |

public enum TelegramClearLogsPresentation {
    public enum Outcome: Equatable {
        case completed(TelegramDiagnosticsClearReceipt)
        case failed(detail: String)
    }

    public static func summary(for receipt: TelegramDiagnosticsClearReceipt) -> String {
        let files = "\(receipt.removedFileCount) diagnostic \(receipt.removedFileCount == 1 ? "file" : "files")"
        let rows = "\(receipt.removedRowCount) \(receipt.removedRowCount == 1 ? "row" : "rows")"
        return "Cleared \(files) containing \(rows)."
    }
}

public enum TelegramTestReplyPresentation {
    public static func summary(for response: TelegramTestResponse) -> String {
        let delivery = "Telegram test sent to \(response.chatId). Bot token verified."
        guard response.pollerRegistered == true else {
            return "\(delivery) Telegram polling is not registered."
        }
        guard response.pollerTicking == true else {
            return "\(delivery) Telegram polling is registered but has not ticked yet."
        }
        return "\(delivery) Telegram polling is registered and ticking."
    }
}

extension NativeAgentEngine {
    var telegramFacePaths: [URL] {
        ["config.json", "state.json", "receipts.jsonl", "blocked.jsonl", "errors.jsonl"]
            .map { dataRoot.appendingPathComponent("telegram/" + $0) }
    }

    @concurrent func telegramFace() async throws -> [PartFace.Section] {
        let status = try await telegram.refresh()
        return [.init(id: ConnectorReadiness.connectionsSection, title: ConnectorReadiness.connectionsTitle, style: .list, rows: [telegramRow(status)]),
                telegramRecords(status)]
    }

    private func telegramRow(_ status: TelegramPresentationSnapshot) -> PartFace.Row {
        let chats = Set(status.allowedChatIds), users = Set(status.allowedUserIds)
        var refused: [String: TelegramBlockedEvent] = [:]
        for event in status.blocked {
            guard let chat = event.chatId, Int64(chat) != nil, !chats.contains(chat), event.userId.map(users.contains) != true,
                  refused[chat].map({ $0.at < event.at }) != false else { continue }
            refused[chat] = event
        }
        let nobody = chats.isEmpty && users.isEmpty
        let asking = status.tokenConfigured && nobody ? refused.values.max { $0.at < $1.at } : nil
        let owner = Self.telegramOwner(chats, users)
        func answers(_ after: Int64?) -> String? {
            guard after != owner else { return nil }
            return (after.map { "After this, only user \($0) can answer my approvals in Telegram." } ?? "After this, nobody can answer my approvals in Telegram.")
                + (owner.map { " Now it is user \($0)." } ?? "")
        }
        func allow(_ chat: String) -> (act: PartFace.Action, means: String) {
            let change = answers(Self.telegramOwner(chats.union([chat]), users))
            return (.init(id: "allow", label: chat.hasPrefix("-") ? "Allow everyone in this group" : "Allow", role: .primary,
                          call: .init("telegram.allow_chat", ["chat": .string(chat)]), confirm: change.map { "Allow chat \(chat)? " + $0 }),
                    change.map { " " + $0 } ?? "")
        }
        let again = PartFace.Action(id: "refresh", label: "Check again", role: .primary, call: .init("telegram.refresh"))
        let sender = PartFace.Action(id: "check", label: "Check sender", role: .primary, call: .init("telegram.check_sender"))
        let token = PartFace.Action(id: "token", label: status.tokenConfigured ? "Replace bot token" : "Enter bot token", role: .primary,
                                    call: .init("telegram.token"))
        let step: (words: String?, tone: PartFace.Tone?, act: PartFace.Action?)
        if let issue = status.credentialIssue {
            step = ("I couldn't read the saved bot token. " + issue, .failed, token)
        } else if !status.tokenConfigured {
            step = ("Not set up. Make a bot with BotFather in Telegram, then enter its token on the card in chat.", .quiet, token)
        } else if let asking, let chat = asking.chatId {
            let group = chat.hasPrefix("-"), allowing = allow(chat)
            step = ("\(group ? "Someone in group" : "Chat") \(chat) wrote" + (asking.textPreview.map { ": “\($0)”" } ?? " to the bot")
                + (group ? ". Everyone in it can reach me once you allow it." : ". Allow it if that's you.") + allowing.means, .attention, allowing.act)
        } else if nobody {
            step = ("Send the bot a message in Telegram, then allow yourself here.", status.enabled ? .attention : nil, status.enabled ? again : sender)
        } else if !status.enabled {
            step = ("Off.", .quiet, nil)
        } else if let message = status.pollStatusMessage {
            step = (message, status.isTransientPollInterruption ? nil : .failed, again)
        } else if let issue = status.routingIssue {
            step = ("I have no model to answer with here. " + issue, .failed, .init(id: "providers", label: "Open Providers", role: .primary, open: "page:providers"))
        } else if !status.pollerEnabled {
            step = ("On, but not listening yet.", .attention, again)
        } else {
            step = ("I'm listening.", .live, nil)
        }
        var actions = [step.act].compactMap { $0 }
        if step.act?.id != "refresh" { actions.append(.init(id: "refresh", label: "Check again", call: again.call)) }
        if status.tokenConfigured, !status.enabled, step.act?.id != "check" {
            actions.append(.init(id: "check", label: "Check sender", call: sender.call))
        }
        if status.tokenConfigured && status.enabled && !nobody {
            actions.append(.init(id: "test", label: "Send a test reply", call: .init("telegram.test")))
        }

        func remove(_ list: String, _ id: String) -> [PartFace.Action] {
            let after = list == "chats" ? Self.telegramOwner(chats.subtracting([id]), users) : Self.telegramOwner(chats, users.subtracting([id]))
            return [.init(id: "remove", label: "Remove", role: .destructive,
                call: .init("telegram.allowlist", ["list": .string(list), "value": .string(id), "change": .string("remove")]),
                confirm: answers(after).map { "Remove \(id)? " + $0 })]
        }
        func answerer(_ id: String) -> String? { owner.map(String.init) == id ? "The one who can answer my approvals in Telegram." : nil }
        func inOrder(_ ids: some Sequence<String>) -> [String] { ids.sorted { (Int64($0) ?? 0, $0) < (Int64($1) ?? 0, $1) } }
        var rows = inOrder(chats).map { chat -> PartFace.Row in
            .init(id: "telegram.chat:" + chat, title: "Chat " + chat, detail: users.isEmpty ? answerer(chat) : nil, value: "Allowed",
                  symbol: "person", actions: remove("chats", chat))
        }
        rows += inOrder(users).map { .init(id: "telegram.user:" + $0, title: "User " + $0, detail: answerer($0), value: "Allowed", symbol: "person", actions: remove("users", $0)) }
        func add(_ list: String, _ title: String, _ hint: String, _ detail: String?) -> PartFace.Row {
            let known = chats.union(users), one = (Int64(1)...).lazy.map { String($0) }.first { !known.contains($0) } ?? "1"
            let after = list == "chats" ? Self.telegramOwner(chats.union([one]), users) : Self.telegramOwner(chats, users.union([one]))
            let now = owner.map { " Now it is user \($0)." } ?? ""
            let question: String? = after == owner ? nil : after == nil
                ? "Allow another person here? After that, nobody can answer my approvals in Telegram." + now
                : "Allow this here? One person you allow becomes the only one who can answer my approvals in Telegram; with more than one, nobody can." + now
            return .init(id: "telegram." + list, title: title, detail: detail, symbol: "person.badge.plus",
                control: .field("", placeholder: hint, confirm: question,
                                call: .init("telegram.allowlist", ["list": .string(list), "change": .string("add")])))
        }
        let away = refused.values.filter { $0.chatId != asking?.chatId || step.act?.id != "allow" }.sorted { $0.at > $1.at }.compactMap { event -> PartFace.Row? in
            guard let chat = event.chatId else { return nil }
            let allowing = allow(chat)
            return .init(id: "telegram.chat:" + chat, title: "Chat " + chat,
                         detail: Self.telegramRefusal(event.reason) + (event.textPreview.map { ": “\($0)”." } ?? ".") + allowing.means,
                         at: event.at, tone: .quiet, actions: [allowing.act])
        }
        if !away.isEmpty {
            rows.append(.init(id: "telegram.turned-away", title: "Chats I turned away", symbol: "person.crop.circle.badge.questionmark", tone: .quiet, rows: away))
        }
        rows.append(add("chats", "Allow a chat", "Numeric chat ID", "Everyone in an allowed group can message me."))
        rows.append(add("users", "Allow a user", "Numeric user ID", nil))
        rows.append(.init(id: "telegram.mention", title: "Only answer when mentioned in a group",
            control: .toggle(status.requireMention, confirm: status.requireMention
                ? "Without a required mention, Telegram can reply in allowed groups without being mentioned." : nil,
                call: .init("setting.set", ["setting": .string("telegram.require_mention")]))))
        if let hearsVoice = status.hearsVoice {
            rows.append(.init(id: "telegram.voice", title: "Voice messages",
                detail: hearsVoice ? "I turn them into words on this Mac." : nil,
                value: hearsVoice ? "On" : "Off", symbol: "waveform",
                actions: hearsVoice ? [.init(id: "voice", label: "Set up Telegram voice", doors: ["mac"], call: .init("telegram.voice_setup"))] : nil))
        }
        if status.tokenConfigured || status.credentialIssue != nil {
            let end = "Disconnecting deletes it from the Keychain and turns Telegram off."
            rows.append(.init(id: "telegram.token", title: "Bot token", detail: "It's kept in this Mac's Keychain. " + end,
                symbol: "key", actions: (step.act?.id == "token" ? [] : [.init(id: "token", label: "Replace bot token", call: token.call)])
                    + [.init(id: "disconnect", label: "Disconnect Telegram", role: .destructive, call: .init("telegram.disconnect"),
                             confirm: "Disconnect Telegram? " + end)]))
        }
        return .init(id: "telegram", title: "Telegram", detail: step.words, at: step.tone == .live ? status.lastReplyAt : nil, symbol: "paperplane", tone: step.tone,
            actions: actions, control: status.tokenConfigured || status.enabled ? .toggle(status.enabled, confirm: status.enabled ? nil : """
                Telegram can reply to allowed chats and users when on, and to everyone in an allowed group.
                """, call: .init("setting.set", ["setting": .string("telegram.enabled")])) : nil,
            rows: rows)
    }

    private static func telegramOwner(_ chats: Set<String>, _ users: Set<String>) -> Int64? {
        TelegramConfig.ownerUserId(allowedChatIds: Set(chats.compactMap(Int64.init)), allowedUserIds: Set(users.compactMap(Int64.init)))
    }

    private static func telegramRefusal(_ reason: String?) -> String {
        switch reason {
        case "not_allowlisted": "Not on the allowed list"
        case "setup_sender_not_admitted": "Seen during setup"
        case "allowlist_empty_fail_closed": "No one is allowed yet"
        case "mention_required": "Not mentioned in the group"
        case "unsupported_slash_command": "A command I don't know"
        case "empty_or_non_text": "Nothing I could read"
        case "no_message": "An update with no message"
        case "chat_handler_not_configured": "Chat wasn't ready"
        default: telegramWords(reason, "turned away")
        }
    }

    private static func telegramWords(_ raw: String?, _ fallback: String) -> String {
        let words = (raw ?? fallback).replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func telegramRecords(_ status: TelegramPresentationSnapshot) -> PartFace.Section {
        var lately = status.receipts.prefix(6).map { receipt in
            PartFace.Row(id: "telegram.reply:" + receipt.id, title: "\(Self.telegramWords(receipt.kind, "reply")) to chat \(receipt.chatId ?? "unknown")",
                detail: [receipt.replyPreview ?? receipt.textPreview ?? "", receipt.model.map { "\($0) / \(receipt.reasoningEffort ?? "default")" } ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: "\n"), at: receipt.at)
        }
        lately += status.blocked.prefix(6).map { event in
            PartFace.Row(id: "telegram.blocked:" + event.id, title: "\(Self.telegramRefusal(event.reason)), from chat \(event.chatId ?? "unknown")",
                         detail: event.textPreview, at: event.at, tone: .quiet)
        }
        lately += status.errors.prefix(4).map { event in
            PartFace.Row(id: "telegram.error:" + event.id, title: "Error: " + Self.telegramWords(event.context, "Telegram"), detail: event.error, at: event.at)
        }
        let unread = [("replies", status.receiptsIssue), ("blocked", status.blockedIssue), ("errors", status.errorsIssue)].compactMap { name, issue in
            issue.map { PartFace.Row(id: "telegram.\(name)-issue", title: "Telegram's records", detail: $0, tone: .failed) }
        }
        let older = max(0, status.receipts.count - 6) + max(0, status.blocked.count - 6) + max(0, status.errors.count - 4)
        return .init(id: "telegram-records", title: "Telegram, lately", style: .timeline, footer: older > 0 ? "\(older) older are not shown." : nil,
            rows: unread + [.init(id: "telegram.logs", title: "Clear Telegram's records",
                detail: "Clearing permanently removes recent replies, blocked-message records, errors and diagnostic logs from this Mac.",
                actions: [.init(id: "clear", label: "Clear logs", role: .destructive, call: .init("telegram.clear_logs"))])]
                + lately.sorted { ($0.at ?? "") > ($1.at ?? "") }, folded: true)
    }

    @MainActor func telegramRefresh() async throws -> String? {
        try await telegramVerb {
            _ = try await telegram.refresh()
            return nil
        }
    }

    @MainActor func telegramToken(turn: Turn) async throws -> String? {
        try await telegramVerb {
            try await connectors.raiseSetupCard("telegram", name: "Telegram",
                why: "You asked to enter the Telegram bot token.", origin: "face:connectors:telegram.token", turn: turn)
        }
    }

    @MainActor func telegramAllowlist(list: String, value: String, change: String) throws -> HostVerbEffect {
        guard ["chats", "users"].contains(list) else {
            throw ToolFailureError("list is chats or users. Nothing was saved.", argumentPath: "list", effects: .none, code: "bad_value")
        }
        let parsed = parseTelegramNumericIDs(value)
        guard parsed.invalidTokens.isEmpty else {
            throw ToolFailureError("""
                These are not usable IDs: \(parsed.invalidTokens.joined(separator: ", ")). Use the numeric chat or user ID. Nothing was saved.
                """, argumentPath: "value", effects: .none, code: "bad_ids")
        }
        let ids = parsed.canonicalIDs
        return { [self] in
            try await telegramVerb {
                let saved = try await telegram.refresh()
                let held = list == "chats" ? saved.allowedChatIds : saved.allowedUserIds
                let kept = switch change {
                case "add": held + ids.filter { !held.contains($0) }
                case "remove": held.filter { !ids.contains($0) }
                default: ids
                }
                if list == "chats" { try await saveTelegramLever(saved, chats: kept) }
                else { try await saveTelegramLever(saved, users: kept) }
                return nil
            }
        }
    }

    @MainActor func telegramAllowChat(_ chat: String) async throws -> HostVerbEffect {
        try await telegramVerb {
            let read = try await telegram.load()
            guard read.blocked.contains(where: { $0.chatId == chat }), Int64(chat) != nil else {
                throw PartCallError(code: "stale_row", message: "That blocked message is no longer readable. Refresh Connectors before allowing it.")
            }
            return { [self] in
                try await telegramVerb {
                    let saved = try await telegram.refresh()
                    guard saved.blocked.contains(where: { $0.chatId == chat }) else {
                        throw PartCallError(code: "stale_row", message: "That blocked message is no longer readable. Refresh Connectors before allowing it.")
                    }
                    try await saveTelegramLever(saved, chats: saved.allowedChatIds + [chat])
                    return "Chat \(chat) may now message me" + (saved.enabled ? "." : " once Telegram is on.")
                }
            }
        }
    }

    @MainActor func telegramCheckSender() async throws -> String? {
        try await telegramVerb {
            let found = try await telegram.discoverTelegramSenders(token: "")
            return found == 0 ? "No messages found. Send your bot a message, then check again."
                : "I heard from \(found == 1 ? "a sender" : "\(found) senders"). Allow your chat on Telegram's row."
        }
    }

    @MainActor func telegramVoiceSetup() async throws -> String? {
        try await telegramVerb {
            NSApp.activate()
            switch await SystemPermissionPreflight.requestSpeechRecognitionIfNotDetermined() {
            case .granted:
                await NativeAgentEngine.retireSystemPermissionCardIfGranted(dataRoot: dataRoot)
                return "Speech recognition is ready for Telegram voice messages."
            case .denied: return "Enable NativeAgent in System Settings → Privacy & Security → Speech Recognition."
            case .restricted: return "Speech recognition is restricted on this Mac."
            case .notDetermined, .unknown: return "Speech recognition permission was not resolved. Try setup again."
            }
        }
    }

    @MainActor private func telegramVerb<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as ToolFailureError { throw error }
        catch let error as PartCallError { throw error }
        catch { throw PartCallError(code: "telegram_action_failed", message: TurnSecretRedactor.redactText(error.localizedDescription)) }
    }

    private func saveTelegramLever(_ saved: TelegramPresentationSnapshot, chats: [String]? = nil, users: [String]? = nil) async throws {
        try await telegram.configureTelegram(token: "", allowedChatIds: chats ?? saved.allowedChatIds,
            allowedUserIds: users ?? saved.allowedUserIds, requireMention: saved.requireMention,
            enabled: saved.enabled,
            restartPollLoop: { _ = await NativeAgentEngine.restartBackgroundLoop(id: "telegram_poll") })
    }
}
