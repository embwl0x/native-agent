import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MacNerves
import NativeAgentShared
import MindCore
import DeskCore
// Blueprint: | `SwiftNativeTelegramBot+Commands.swift` | Telegram slash commands dispatched into their destination conversation. |

extension SwiftNativeTelegramBot {
    public func dispatchSwiftSlashCommandDetailed(
        _ command: TelegramParsedSlashCommand,
        destination: TelegramDestination,
        fromUserId: Int? = nil,
        chatType: String? = nil,
        turn: Turn
    ) async throws -> TelegramSlashDispatchOutcome {
        let args = command.args
        let deps = completenessDeps
        let surface = "telegram"
        var afterReplySent: (@Sendable () -> Void)?
        let reply = try await { () async throws -> String? in
        switch command.definition.handler {
        case .new:
            let sessionId = try await TelegramSessionStore(dataRoot: dataRoot).startNewSession(destination: destination)
            return "Started new Telegram conversation: \(sessionId)"
        case .session:
            return try await dispatchSessionCommand(args: args, destination: destination)
        case .sessions:
            let sessions = try await TelegramSessionStore(dataRoot: dataRoot)
                .recentSessions(destination: destination, fromUserId: fromUserId, limit: 8)
            if sessions.isEmpty {
                return "No conversations found."
            }
            let lines = sessions.map { session -> String in
                let updated = session.updatedAt.map { ", updated \($0)" } ?? ""
                return "\(session.id) - \(session.title) (\(session.source), \(session.messageCount) message(s)\(updated))"
            }
            return (["Recent conversations:"] + lines + ["Use /resume <id> to bind this Telegram chat."])
                .joined(separator: "\n")
        case .resume:
            let requested = args.first ?? ""
            let status = try await TelegramSessionStore(dataRoot: dataRoot)
                .bindSession(destination: destination, requestedSessionId: requested, fromUserId: fromUserId)
            return """
            Resumed Telegram conversation: \(status.sessionId)
            Persona: \(status.persona)
            Messages: \(status.messageCount)
            """
        case .persona:
            let store = TelegramSessionStore(dataRoot: dataRoot)
            let persona = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if persona.isEmpty {
                let current = store.persona() ?? "NativeAgent"
                return "Persona: \(current)"
            }
            let saved = try await store.setPersona(destination: destination, persona: persona)
            return "Persona set to \(saved) for all conversations."
        case .remember, .note:
            return await memoryCommandReply(command: command.definition.name, args: args, turn: turn)
        case .scratch:
            guard let key = args.first else { return "/scratch requires <key> <value>" }
            let value = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return "/scratch requires <key> <value>" }
            let sessionId = try await TelegramSessionStore(dataRoot: dataRoot)
                .writeScratch(destination: destination, key: key, value: value)
            return "Wrote scratch \(key) for Telegram conversation \(sessionId)"
        case .tools:
            return """
            Telegram tools use the same Swift chat tool loop and app-wide permissions as the Mac app.
            Tool and skill progress is surfaced in Telegram while the assistant works.
            Available controls: \(TelegramCommandRegistry.menuCommandNames.map { "/\($0)" }.joined(separator: " "))
            """
        case .provider:
            guard let routing = deps?.routing else { return nil }
            let menu = try await routing.modelMenuForSurface(surface)
            return menu.currentProvider

        case .model:
            guard let routing = deps?.routing else { return nil }
            let menu = try await routing.modelMenuForSurface(surface)
            let decision: TelegramModelPickerDecision
            do { decision = try await modelPicker("command", menu: menu, args: args, turn: turn) }
            catch { return "Telegram model picker failed: \(error.localizedDescription)" }
            do {
                if let selection = decision.selection {
                    try Task.checkCancellation()
                    try await routing.saveModelSelection(
                        surface: surface,
                        provider: selection.providerId,
                        model: selection.modelId, turn: turn
                    )
                }
                return [decision.reply, menu.catalogIssues.isEmpty ? nil : menu.catalogIssues].compactMap { $0 }.joined(separator: "\n")
            } catch {
                return "Failed to set Telegram model: \(error.localizedDescription)"
            }

        case .think:
            guard let routing = deps?.routing else {
                return "think_routing_unavailable: Think was not changed. Open Providers → Chat to check model routing."
            }
            let capabilities = try await routing.modelMenuForSurface(surface).currentCapabilities
            guard let efforts = capabilities.reasoningEfforts else {
                return "think_capabilities_unavailable: The selected model's Think controls are unknown. Open Providers → Chat to check the selected model."
            }
            let valid = Set(efforts)
            if valid.isEmpty {
                return "think_unsupported: The selected model has no Think control. Send /model to choose a model with Think."
            }
            guard let arg = args.first, valid.contains(arg.lowercased()) else {
                return "think_invalid: Choose a supported Think level. Send /think <\(valid.sorted().joined(separator: "|"))>."
            }
            let effort = arg.lowercased()
            do {
                try await routing.saveModelConfig(surface: surface, key: "reasoning_effort", value: effort, turn: turn)
                return "Think set to \(effort)"
            } catch {
                return "think_save_failed: \(error.localizedDescription). Open Providers → Chat to check the saved Think level."
            }

        case .fast:
            guard let routing = deps?.routing else { return nil }
            let capabilities = try await routing.modelMenuForSurface(surface).currentCapabilities
            guard let supportsFast = capabilities.supportsFast else {
                return "fast_capabilities_unavailable: The selected model's Fast control is unknown. Refresh models in Providers."
            }
            guard supportsFast else {
                return "/fast is unsupported for the selected model."
            }
            guard let arg = args.first?.lowercased(), ["on", "off"].contains(arg) else {
                return "Usage: /fast <on|off>"
            }
            let tier = arg == "on" ? "priority" : "default"
            do {
                try await routing.saveModelConfig(surface: surface, key: "service_tier", value: tier, turn: turn)
                return "Fast mode \(arg == "on" ? "enabled" : "disabled") for Telegram."
            } catch {
                return "Failed to set Fast mode: \(error.localizedDescription)"
            }

        case .brain:
            guard let routing = deps?.routing else { return nil }
            let menu = try await routing.modelMenuForSurface(surface)
            return "Brain: \(menu.currentModel)@\(menu.currentProvider)"

        case .help:
            do { return try await commandProjection().help }
            catch { return "Telegram commands part unavailable: \(error.localizedDescription)" }

        case .restart:
            let outcome = await dispatchRestartCommand(
                args: args, chatId: destination.chatId, fromUserId: fromUserId, chatType: chatType
            )
            afterReplySent = outcome.afterReplySent
            return outcome.reply
        case .status, .stop, .retry, .approve, .deny:
            return nil
        }
        }()
        return TelegramSlashDispatchOutcome(reply: reply, afterReplySent: afterReplySent)
    }

    private func dispatchSessionCommand(args: [String], destination: TelegramDestination) async throws -> String {
        let store = TelegramSessionStore(dataRoot: dataRoot)
        let subcommand = args.first?.lowercased() ?? "status"
        switch subcommand {
        case "new", "reset", "clear":
            let sessionId = try await store.startNewSession(destination: destination)
            return "Started new Telegram conversation: \(sessionId)"
        case "status", "current":
            let status = try await store.status(destination: destination)
            return """
            Telegram conversation: \(status.sessionId)
            Persona: \(status.persona)
            Messages: \(status.messageCount)
            """
        default:
            return "/session supports status|new|reset"
        }
    }
}
