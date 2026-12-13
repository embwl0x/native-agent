import Foundation
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TelegramFacade+Commands.swift` | Checked token/configuration mutations and diagnostic receipts |

public struct TelegramDiagnosticsClearReceipt: Equatable, Sendable {
    public let removedFileCount: Int
    public let removedRowCount: Int
}

extension TelegramFacade {
    public nonisolated static func tokenValidationMessage(for draft: String) -> String? {
        let token = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        let pieces = token.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2,
              !pieces[0].isEmpty,
              !pieces[1].isEmpty,
              pieces[0].allSatisfy(\.isNumber),
              pieces[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else {
            return "Enter a BotFather token in numeric-bot-ID:secret form. The token was not saved."
        }
        return nil
    }


    public nonisolated func configureTelegram(
        token: String,
        allowedChatIds: [String],
        allowedUserIds: [String],
        requireMention: Bool,
        model: String,
        reasoningEffort: String,
        enabled: Bool,
        restartPollLoop: (@Sendable () async -> Void)? = nil
    ) async throws {
        let root = dataRoot
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = try CredentialFileLock.withLock(root.appendingPathComponent("telegram/config.json")) {
            let configuration = try TelegramConfig.loadSavedConfiguration(dataRoot: root, resolveCredential: false)
            return (configuration: configuration, revision: try TelegramConfig.savedRevision(dataRoot: root))
        }
        let existing = snapshot.configuration
        let chatIds = try Self.telegramIDs(
            allowedChatIds,
            invalid: TelegramConfigurationError.invalidAllowedChatID
        )
        let userIds = try Self.telegramIDs(
            allowedUserIds,
            invalid: TelegramConfigurationError.invalidAllowedUserID
        )
        let effectiveEnabled = (!trimmedToken.isEmpty || existing?.tokenConfigured == true) && enabled
        guard !effectiveEnabled || !chatIds.isEmpty || !userIds.isEmpty else {
            throw TelegramConfigurationError.destinationRequired
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty || !trimmedEffort.isEmpty {
            var body: [String: JSONValue] = ["surface": .string("telegram")]
            if !trimmedModel.isEmpty {
                body["model"] = .string(trimmedModel)
            }
            if !trimmedEffort.isEmpty {
                body["reasoningEffort"] = .string(trimmedEffort)
            }
            try await ProviderRouter(dataRoot: root).saveModelConfig(.object(body))
        }
        let cfg = TelegramConfig(
            botToken: trimmedToken,
            allowedChatIds: chatIds,
            allowedUserIds: userIds,
            requireMention: requireMention,
            enabled: effectiveEnabled,
            voiceTranscriptionEnabled: existing?.voiceTranscriptionEnabled ?? TelegramConfig.defaultVoiceTranscriptionEnabled,
            voiceMaxBytes: existing?.voiceMaxBytes ?? TelegramConfig.defaultVoiceMaxBytes
        )
        do {
            try TelegramConfig.saveToDisk(cfg, dataRoot: root,
                expectedRevision: snapshot.revision,
                keepExistingToken: trimmedToken.isEmpty)
        } catch {
            throw TelegramConfigurationError.persistenceFailed(error.localizedDescription)
        }
        if let restartPollLoop { await restartPollLoop() }
    }

    public nonisolated func discoverTelegramSenders(token: String) async throws -> Int {
        let root = dataRoot
        let saved = try TelegramConfig.loadSavedConfiguration(dataRoot: root)
        guard saved?.enabled != true else {
            throw TelegramConfigurationError.persistenceFailed(
                "Turn Telegram off and save before checking senders; the active poller already records blocked senders.")
        }
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = typed.isEmpty ? (saved?.botToken ?? "") : typed
        guard !effective.isEmpty else { throw TelegramConfigurationError.persistenceFailed("Enter or save your bot token first.") }
        return try await TelegramPollLoop.discoverSenders(token: effective, dataRoot: root)
    }

    private nonisolated static func telegramIDs(
        _ rawIDs: [String],
        invalid: (String) -> TelegramConfigurationError
    ) throws -> Set<Int64> {
        var ids = Set<Int64>()
        for rawID in rawIDs {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = Int64(trimmed), !trimmed.isEmpty else {
                throw invalid(rawID)
            }
            ids.insert(id)
        }
        return ids
    }

    public nonisolated func sendTelegramTestReply(chatId: String?, manager: BackgroundLoopLifetimes) async throws -> TelegramTestResponse {
        let result = try await TelegramBot(dataRoot: dataRoot).sendTestMessage(message: nil, chatId: chatId)
        var response = TelegramTestResponse(result: result)
        let loopStatus = await manager.status()
            .first { $0.name == "telegram_poll" }
        response.tokenConfigured = true
        response.pollerRegistered = loopStatus != nil
        response.pollerTicking = loopStatus?.running == true
            && (loopStatus?.runCount ?? 0) > 0
            && loopStatus?.lastRun != nil
        return response
    }

    public nonisolated func clearTelegramDiagnostics() async throws -> TelegramDiagnosticsClearReceipt {
        let root = dataRoot
        let receipt = try await TelegramBot(dataRoot: root).clearLogs()
        try await recordTelegramDiagnosticsCleared(root: root)
        return receipt
    }

    private nonisolated func recordTelegramDiagnosticsCleared(root: URL) async throws {
        try await TelegramPollLoop.mutateState(dataRoot: root) { object in
            let marker = ISO8601DateFormatter().string(from: Date())
            object["lastDiagnosticsClearedAt"] = .string(marker)
        }
    }
}

extension TelegramFacade {
    public nonisolated func disconnectTelegram() async throws {
        let root = dataRoot
        try await DurableFiles.withFileLock(root.appendingPathComponent("telegram/config.json")) {
            let existing = try TelegramConfig.loadSavedConfiguration(dataRoot: root, resolveCredential: false)
            _ = try await ProviderRouter(dataRoot: root).checkedRoutingSnapshot()
            try TelegramConfig.saveToDisk(TelegramConfig(
                botToken: "",
                allowedChatIds: existing?.allowedChatIds ?? [],
                allowedUserIds: existing?.allowedUserIds ?? [],
                requireMention: existing?.requireMention ?? false,
                enabled: false,
                voiceTranscriptionEnabled: existing?.voiceTranscriptionEnabled ?? TelegramConfig.defaultVoiceTranscriptionEnabled,
                voiceMaxBytes: existing?.voiceMaxBytes ?? TelegramConfig.defaultVoiceMaxBytes
            ), dataRoot: root)
        }
    }

    public nonisolated func mobileTelegramSnapshot(manager: BackgroundLoopLifetimes) async throws -> MobileTelegramSnapshot {
        let root = dataRoot
        let url = root.appendingPathComponent("telegram/config.json")
        return try await DurableFiles.withFileLock(url) {
            try TelegramConfig.validateMobileConfiguration(at: root)
            let routing = try await ProviderRouter(dataRoot: root).checkedRoutingSnapshot()
            let status = try await TelegramFacade(dataRoot: root).loadStatus(
                manager: manager, routingSnapshot: routing
            )
            if let issue = status.routingIssue {
                throw ProviderRoutingError.configurationFailed(issue)
            }
            guard let model = status.model else {
                throw TelegramConfigurationError.existingConfigurationUnreadable
            }
            let enabled = status.tokenConfigured && status.enabled
            return MobileTelegramSnapshot(
                observedAt: Date().timeIntervalSince1970,
                tokenConfigured: status.tokenConfigured,
                enabled: enabled, requireMention: status.requireMention,
                allowedChatIDs: status.allowedChatIds,
                allowedUserIDs: status.allowedUserIds,
                model: model,
                pollerRunning: enabled && status.pollerEnabled,
                pollStatusMessage: status.pollStatusMessage,
                lastSuccessfulPollAt: status.lastPollAt
            )
        }
    }
}
