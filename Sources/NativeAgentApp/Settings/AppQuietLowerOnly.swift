import BodyRuntime
import NativeAgentShared
import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import DeskCore

// Blueprint: | `AppQuietLowerOnly.swift` | `AppQuietSettingsHost`, `AppQuietToolHost`: Connector commands; Full Mac ownership |

extension AppQuietSettingsHost {
    var statusForAgent: String { appModel.statusForAgent }
    var activityCaptureEnabled: Bool {
        get async throws { try await appModel.engine.activityWatch.checkedPolicy().captureEnabled }
    }
    var activityModelAccessEnabled: Bool {
        get async throws { try await appModel.engine.activityWatch.checkedPolicy().allowModelAccess }
    }
    var restartQuietTelegram: @Sendable () async -> Void {
        { [loops = appModel.backgroundLoopsManager] in _ = await NativeAgentEngine.restartBackgroundLoop(id: "telegram_poll", manager: loops) }
    }
    var restartQuietSlack: @Sendable () async -> Void {
        { _ = await NativeAgentEngine.restartBackgroundLoop(id: "slack_socket_mode") }
    }
    func saveChromeControlEnabled(_ enabled: Bool) async { await appModel.saveChromeControlEnabled(enabled) }
    func saveKillSwitchEnabled(_ enabled: Bool) async -> Bool { await appModel.saveKillSwitchEnabled(enabled) }
    func setActivityCaptureEnabled(_ enabled: Bool) async { await appModel.engine.activityWatch.setCaptureEnabled(enabled) }
    func setActivityModelAccessEnabled(_ enabled: Bool) async { await appModel.engine.activityWatch.setModelAccessEnabled(enabled) }
    func configureQuietTelegram(chats: [String], users: [String], mention: Bool, enabled: Bool) async throws {
        try await appModel.engine.telegram.configureTelegram(
            token: "", allowedChatIds: chats, allowedUserIds: users, requireMention: mention,
            enabled: enabled)
    }
    func refreshQuietTelegram() async { _ = await appModel.refreshTelegram() }
    func slackIsEnabled() async throws -> Bool {
        let connectors = try await appModel.engine.connectors.refresh().get()
        guard let slack = connectors.first(where: { $0.id == "slack" }) else {
            throw QuietSettingError.unavailable("Slack is absent from the checked connector inventory. Read Connectors before changing its ingress policy.")
        }
        return slack.enabled
    }
    func refreshQuietConnectors() async { _ = await appModel.refreshForSidebarItem(.connectors) }
    @concurrent nonisolated func slackIngressPolicy(dataRoot: URL) async throws -> (allowedChannelIds: Set<String>, allowedUserIds: Set<String>, requireMention: Bool) {
        try Task.checkCancellation()
        let policy = try SlackSocketModeConfig.loadIngressPolicy(dataRoot: dataRoot)
        return (policy.allowedChannelIds, policy.allowedUserIds, policy.requireMention)
    }
    func saveSlackIngress(channels: Set<String>, users: Set<String>, mention: Bool, dataRoot: URL) async -> (ok: Bool, error: String?) {
        let result = await NativeOAuthFlow.saveSlackToken(
            "", appToken: "", allowedChannelIds: channels, allowedUserIds: users,
            requireMention: mention, dataRoot: dataRoot)
        return (result.ok, result.error)
    }
}


extension AppQuietToolHost {
    func connectionsFence(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        do {
            if try await prepareConnections(verb: verb, input: input, turn: turn) != nil { return nil }
        } catch { return NativeAgentEngine.prepareRefusal(error, verb: verb) }
        return await appModel.engine.connectionsFence(verb, input: input, turn: turn)
    }

    private func prepareConnections(verb: String, input: [String: JSONValue], turn: Turn) async throws -> (@MainActor () async throws -> JSONValue)? {
        func decided(_ tool: String) {
            BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: tool, sessionID: input["__session_id"]?.scalarText,
                                   dataRoot: appModel.engine.dataRoot)
        }
        switch verb {
        case "connector_off", "connector_on":
            let on = verb == "connector_on"
            let connector = try await namedSwitch(verb: verb, input: input).get()
            return { [self] in
                guard connector.enabled != on else {
                    return try ConnectorEntry(connector, enabled: on, changed: false,
                                              detail: "\(connector.name) is already \(on ? "on" : "off").").answer(status: "ok")
                }
                switch await appModel.updateConnector(connector, enabled: on) {
                case .verified:
                    if on {
                        BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: "connector.on \(connector.id)",
                                               sessionID: input["__session_id"]?.scalarText,
                                               dataRoot: appModel.engine.dataRoot)
                    }
                    return try ConnectorEntry(connector, enabled: on, changed: true, detail: on ? "\(connector.name) is on."
                        : "\(connector.name) is off. Below Full Mac, only the user can turn it back on.").answer(status: "ok")
                case .failed(let detail):
                    let line = appModel.statusCause == nil ? detail : appModel.statusForAgent
                    return AppToolExecutor.failure("\(verb)_failed",
                        "\(line) \(connector.name) may still be \(on ? "off" : "on"); read app {page:\"connectors\"}, then retry.",
                        extra: ["id": .string(connector.id), "effects": .string("unknown")])
                }
            }
        case "connector_disconnect":
            let connector = try await namedConnector(input).get()
            return { [self] in
                do { _ = try await NativeAgentEngine.live.connectors.disconnectMobileConnector(id: connector.id) } catch {
                    return AppToolExecutor.failure("connector_disconnect_failed",
                        "\(error.localizedDescription) Read app {page:\"connectors\"} for where \(connector.name) stands.",
                        extra: ["id": .string(connector.id), "effects": .string("unknown")])
                }
                _ = await appModel.refreshForSidebarItem(.connectors)
                decided("connector.disconnect \(connector.id)")
                return try ConnectorEntry(connector, enabled: false, changed: true,
                                          detail: "\(connector.name) is disconnected and off. Signing back in is the owner's.").answer(status: "ok")
            }
        case "pairing_remove":
            let (store, phone) = try await namedPhone(input).get()
            return {
                guard await self.appModel.engine.removePhone(id: phone.id) else {
                    return AppToolExecutor.failure(
                        "pairing_remove_failed",
                        (store.message ?? "The removal did not save.") + " The phone is as it was.",
                        extra: ["id": .string(phone.id), "effects": .string("unknown")]
                    )
                }
                decided("pairing.remove \(phone.id)")
                return try PhoneEntry(id: phone.id, changed: true,
                                      detail: "Removed the phone: it no longer decides approvals. Only the user can pair it again.").answer(status: "ok")
            }
        default: return nil
        }
    }

    private func namedConnector(_ input: [String: JSONValue]) async -> Result<ConnectorRecord, QuietArgumentRefusal> {
        let wanted = input["id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let connectors: [ConnectorRecord]
        do { connectors = try await appModel.engine.connectors.refresh().get() }
        catch { return .failure(QuietArgumentRefusal(ChatToolOutcome.failure(error: error, tool: "app"))) }
        guard let connector = connectors.first(where: { $0.id.lowercased() == wanted || $0.name.lowercased() == wanted }) else {
            return .failure(QuietArgumentRefusal(AppToolExecutor.failure("unknown_connector",
                "No connector is called \(wanted.isEmpty ? "that" : wanted). Pass id, one of the ids below.",
                extra: ["ids": .array(connectors.map { .string($0.id) }), "argument_path": .string("args.id")])))
        }
        return .success(connector)
    }

    private func namedSwitch(verb: String, input: [String: JSONValue]) async -> Result<ConnectorRecord, QuietArgumentRefusal> {
        let on = verb == "connector_on"
        let named = await namedConnector(input)
        guard case .success(let connector) = named, let value = input["value"], value != .bool(on) else { return named }
        return .failure(QuietArgumentRefusal(AppToolExecutor.failure("stale_switch", """
            \(connector.name)'s switch moved since it was read: \(verb) does not turn it \(on ? "off" : "on"). Read Connectors again.
            """, extra: ["id": .string(connector.id), "argument_path": .string("args.value")])))
    }

    private func namedPhone(_ input: [String: JSONValue]) async -> Result<(PairedPhoneStore, PairedPhoneStore.Phone), QuietArgumentRefusal> {
        guard let store = appModel.engine.sync.owner?.pairedPhones else {
            return .failure(QuietArgumentRefusal(AppToolExecutor.failure("pairing_unavailable", "Pairing is unavailable, so nothing was removed.")))
        }
        guard let kept = await store.checkedPhones() else {
            return .failure(QuietArgumentRefusal(AppToolExecutor.failure("pairing_unavailable",
                (store.message ?? "The paired phones could not be read.") + " Nothing was removed.")))
        }
        let phones = kept.filter { $0.status != .removed }
        let wanted = input["id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let phone = phones.first(where: { $0.id == wanted }) else {
            return .failure(QuietArgumentRefusal(AppToolExecutor.failure("unknown_phone",
                "No paired or waiting phone has that id. Pass id, one of the ids below.",
                extra: ["ids": .array(phones.map { .string($0.id) }), "argument_path": .string("args.id")])))
        }
        return .success((store, phone))
    }

    func connections(verb: String, input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        func text(_ key: String) -> String {
            JSONValue.trimmedScalarTextOrEmpty(input[key])
        }
        func outcome(_ result: AppMutationResult) throws -> JSONValue {
            try HostWords(result.agentMessage).answer(status: result.succeeded ? "ok" : "failed")
        }
        func decided(_ tool: String) {
            BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: tool, sessionID: input["__session_id"]?.scalarText,
                                   dataRoot: appModel.engine.dataRoot)
        }
        let effect: (@MainActor () async throws -> JSONValue)?
        do { effect = try await prepareConnections(verb: verb, input: input, turn: turn) }
        catch { return NativeAgentEngine.prepareRefusal(error, verb: verb) }
        if let effect { return try await effect() }
        switch verb {
        case "telegram_disconnect":
            let result = await appModel.clearTelegramToken()
            let loops = appModel.backgroundLoopsManager
            Task.detached {
                await TelegramTurns.shared.restartWhenIdle {
                    _ = await NativeAgentEngine.restartBackgroundLoop(id: "telegram_poll", manager: loops)
                }
            }
            if result.succeeded { decided("telegram.disconnect") }
            return try outcome(result)
        case "telegram_repair":
            do {
                return try await TelegramUpdateInbox.repair(dataRoot: appModel.engine.dataRoot, inbox: text("inbox"))
            } catch {
                return ChatToolOutcome.failure(error: error, tool: "app")
            }
        case "telegram_test":
            return try outcome(await appModel.testTelegram())
        case "telegram_clear_logs":
            await appModel.clearTelegramLogs()
            switch appModel.telegramClearLogsOutcome {
            case .completed(let receipt)?:
                return try HostRemoval(appModel.statusForAgent, removedRows: receipt.removedRowCount).answer(status: "ok")
            case .failed(let detail)?:
                let line = appModel.statusCause == nil ? detail : appModel.statusForAgent
                return AppToolExecutor.failure(
                    "clear_logs_failed",
                    line + " The logs are as they were; retry, or read \(AppToolExecutor.doorDoctor).",
                    extra: ["effects": .string("unknown")]
                )
            case nil:
                return AppToolExecutor.failure("clear_logs_busy", "A clear is already running; read app {page:\"connectors\"} in a moment.")
            }
        default:
            return await appModel.engine.connectionsVerb(verb, input: input, turn: turn)
        }
    }
}
