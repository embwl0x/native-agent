import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MacNerves
import NativeAgentShared
import MindCore
import DeskCore
// Blueprint: | `TelegramBot.swift` | Telegram bot client, checked configuration and send lanes. |

public struct TelegramSlashDispatchOutcome: Sendable {
    public let reply: String?
    public let afterReplySent: (@Sendable () -> Void)?

    public init(reply: String?, afterReplySent: (@Sendable () -> Void)? = nil) {
        self.reply = reply
        self.afterReplySent = afterReplySent
    }
}

public struct TelegramBotCompletenessDeps: Sendable {
    public let routing: TelegramProviderRoutingBridge?
    public let memory: TelegramMemoryWriterBridge?
    public let restart: TelegramRestartBridge?

    public init(
        routing: TelegramProviderRoutingBridge? = nil,
        memory: TelegramMemoryWriterBridge? = nil,
        restart: TelegramRestartBridge? = nil
    ) {
        self.routing = routing
        self.memory = memory
        self.restart = restart
    }
}

public actor TelegramBot {
    let dataRoot: URL
    let completenessDeps: TelegramBotCompletenessDeps?
    let partCall: TelegramPartCall?
    let partFace: PartFaces.Call?
    var commandFaces: Task<PartFaces, Never>?

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        completenessDeps: TelegramBotCompletenessDeps? = nil,
        partCall: TelegramPartCall? = nil,
        partFace: PartFaces.Call? = nil
    ) {
        self.dataRoot = dataRoot
        self.completenessDeps = completenessDeps
        self.partCall = partCall
        self.partFace = partFace
    }

    func approvalStatus(destination: TelegramDestination) async -> JSONValue {
        do {
            let pending = try await ApprovalInbox(root: dataRoot).list(filter: .pending)
            var count = 0
            for record in pending {
                guard case .object(let payload) = record.payload,
                      case .object(let route)? = payload["telegram"] else { continue }
                func identifier(_ value: JSONValue?) throws -> Int? {
                    switch value {
                    case nil, .null?: return nil
                    case .int(let number)?:
                        if let result = Int(exactly: number) { return result }
                    case .double(let number)?:
                        if let result = Int(exactly: number) { return result }
                    case .string(let string)?:
                        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if value.isEmpty { return nil }
                        if let result = Int(value) { return result }
                    default: break
                    }
                    throw TelegramBotError.underlying("approval destination unavailable")
                }
                guard let chat = try identifier(route["chatId"]) else {
                    throw TelegramBotError.underlying("approval destination unavailable")
                }
                guard chat == destination.chatId else { continue }
                if try identifier(route["threadId"]) == destination.threadId { count += 1 }
            }
            return .object(["status": .string("available"), "count": .int(Int64(count))])
        } catch {
            return .object(["status": .string("unavailable")])
        }
    }

    public nonisolated static func readTransportStatus(
        dataRoot: URL, manager: BackgroundLoopLifetimes
    ) async -> (status: TelegramStatus, configuration: Result<TelegramConfig?, Error>, stateError: Error?,
                credentialError: Error?, pollBackoffFailures: Int?, lastDiagnosticsClearedAt: String?, voiceTranscription: TelegramVoiceTranscriptionStatus) {
        let checked = TelegramConfig.readConfigurationStatus(dataRoot: dataRoot)
        let configuration = checked.configuration
        let cfg: TelegramConfig?
        let configurationError: Error?
        switch configuration {
        case .success(let value): cfg = value; configurationError = nil
        case .failure(let error): cfg = nil; configurationError = error
        }
        var stateObj: [String: JSONValue] = [:]
        var stateError: Error?
        do { stateObj = try await TelegramPollLoop.readState(dataRoot: dataRoot) }
        catch { stateError = error }
        if let loop = await manager.loopRunner(loopId: "telegram_poll") as? TelegramPollLoop,
           let polledAt = await loop.lastSuccessfulPollAt {
            stateObj["lastPollAt"] = .string(ISO8601DateFormatter().string(from: polledAt))
        }
        let commandMenu = stateObj["commandMenu"] ?? .object([
            "commandCount": .int(Int64(TelegramCommandRegistry.menuCommandNames.count)),
            "registryVersion": .string(TelegramCommandRegistry.version),
            "synced": .bool(false),
        ])
        let voice = TelegramVoiceTranscriptionStatus(
            enabled: cfg?.voiceTranscriptionEnabled ?? TelegramConfig.defaultVoiceTranscriptionEnabled,
            backend: TelegramVoiceTranscriptionBackends.appleSpeech,
            model: TelegramVoiceTranscriptionBackends.appleSpeechModel,
            maxBytes: cfg?.voiceMaxBytes ?? TelegramConfig.defaultVoiceMaxBytes)
        let extras: [String: JSONValue] = [
            "allowedChatIds": .array((cfg?.allowedChatIds.sorted() ?? []).map { .string(String($0)) }),
            "allowedUserIds": .array((cfg?.allowedUserIds.sorted() ?? []).map { .string(String($0)) }),
            "requireMention": .bool(cfg?.requireMention ?? false),
            "lastPollAt": stateObj["lastPollAt"] ?? .null,
            "commandMenu": commandMenu,
            "voiceTranscription": .object([
                "enabled": .bool(voice.enabled),
                "backend": .string(voice.backend),
                "model": .string(voice.model),
                "maxBytes": .int(Int64(voice.maxBytes)),
            ]),
        ]
        let pollerRunning = await manager.isRunning(loopId: "telegram_poll")
        func integer(_ value: JSONValue?) -> Int? {
            if case .bool(let value)? = value { return value ? 1 : 0 }
            return (value?.integerValue.flatMap(Int.init(exactly:)) ?? value?.stringValue.flatMap(Int.init))
        }
        let status = TelegramStatus(
            enabled: cfg?.enabled ?? false,
            tokenConfigured: cfg?.tokenConfigured ?? false,
            pollerEnabled: pollerRunning,
            lastSeenUpdateId: integer(stateObj["lastSeenUpdateId"]),
            lastSeenAt: stateObj["lastSeenAt"]?.stringValue,
            lastReplyAt: stateObj["lastReplyAt"]?.stringValue,
            lastError: configurationError?.localizedDescription ?? checked.credentialError?.localizedDescription
                ?? stateError?.localizedDescription ?? stateObj["lastError"]?.stringValue
                ?? (cfg == nil ? "No bot token saved — paste one to enable." : nil),
            extras: .object(extras)
        )
        return (status, configuration, stateError, checked.credentialError, integer(stateObj["pollBackoffFailures"]),
                stateObj["lastDiagnosticsClearedAt"]?.stringValue, voice)
    }

    public func sendTestMessage(message: String?, chatId: String?) async throws -> TelegramTestResult {
        let root = dataRoot
        let target = chatId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = try TelegramConfig.loadSavedConfiguration(dataRoot: root)
        let admittedToken = try await Self.testReplyConfiguration(saved, to: target, dataRoot: root).botToken
        let delivery: Result<TelegramTestResult, Error>
        do {
            delivery = try await _tgSendInChatLane(chatId: Int(target)) {
                let current: TelegramConfig?
                do { current = try TelegramConfig.loadSavedConfiguration(dataRoot: root) }
                catch {
                    try? await Self.recordTestError("Telegram test reply failed: \(error.localizedDescription)", dataRoot: root)
                    return .failure(error)
                }
                let config: TelegramConfig
                do { config = try await Self.testReplyConfiguration(current, to: target, dataRoot: root, matching: admittedToken) }
                catch { return .failure(error) }
                let result = try await TelegramPollLoop._tgPostJSON(token: config.botToken, method: "sendMessage",
                    resultType: TelegramTestResult.self) {
                    try JSONSerialization.data(withJSONObject: [
                        "chat_id": target,
                        "text": text.flatMap { $0.isEmpty ? nil : $0 } ?? "NativeAgent Telegram test reply: online."
                    ])
                }
                return .success(try result.value)
            }
        } catch {
            let failure: Error
            if error is TelegramAPIFailure || error is TelegramBotError { failure = error }
            else { failure = TelegramBotError.underlying(error.localizedDescription) }
            try? await Self.recordTestError("Telegram test reply failed: \(failure.localizedDescription)", dataRoot: root)
            throw failure
        }
        let result = try delivery.get()
        try await TelegramPollLoop.mutateState(dataRoot: root) { object in
            object.removeValue(forKey: "lastError")
            object["lastReplyAt"] = .string(ISO8601DateFormatter().string(from: Date()))
        }
        return result
    }

    private static func testReplyConfiguration(
        _ config: TelegramConfig?, to target: String, dataRoot: URL, matching admittedToken: String? = nil
    ) async throws -> TelegramConfig {
        let reason: String
        if let config, config.enabled, !config.botToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let allowlist = Set(config.allowedChatIds.map(String.init)).union(config.allowedUserIds.map(String.init))
            if !config.botToken.contains(":") {
                reason = "Telegram test reply was not sent: the saved bot token is malformed."
            } else if allowlist.isEmpty {
                reason = "Telegram test reply was not sent: save at least one allowed chat or user ID."
            } else if !allowlist.contains(target) {
                reason = "Telegram test reply was not sent: its target is not in the saved allowlist."
            } else if let admittedToken, config.botToken != admittedToken {
                reason = "Telegram test reply was not sent: the saved bot token changed while the test was waiting."
            } else {
                return config
            }
        } else {
            reason = "Telegram test reply needs saved, enabled bot credentials."
        }
        try await recordTestError(reason, dataRoot: dataRoot)
        throw TelegramBotError.underlying(reason)
    }

    private static func recordTestError(_ reason: String, dataRoot: URL) async throws {
        try await TelegramPollLoop.mutateState(dataRoot: dataRoot) { object in
            object["lastError"] = .string(reason)
        }
    }

    public func clearLogs() async throws -> TelegramDiagnosticsClearReceipt {
        let telegramDir = dataRoot.appendingPathComponent("telegram", isDirectory: true)
        try FileManager.default.createDirectory(at: telegramDir, withIntermediateDirectories: true)
        let logs = telegramDir.appendingPathComponent("logs.jsonl")
        let receipts = telegramDir.appendingPathComponent("receipts.jsonl")
        let blocked = telegramDir.appendingPathComponent("blocked.jsonl")
        let errors = telegramDir.appendingPathComponent("errors.jsonl")
        return try await DurableFiles.withFileLock(logs) {
            try await DurableFiles.withFileLock(receipts) {
                try await DurableFiles.withFileLock(blocked) {
                    try await DurableFiles.withFileLock(errors) {
                        try Self.removeCountedDiagnostics([logs, receipts, blocked, errors, errors.appendingPathExtension("1")])
                    }
                }
            }
        }
    }

    private static func removeCountedDiagnostics(_ paths: [URL]) throws -> TelegramDiagnosticsClearReceipt {
        let counted = try paths.compactMap { file -> (path: URL, rows: Int)? in
            do {
                let data = try Data(contentsOf: file)
                return (file, data.split(separator: 0x0A, omittingEmptySubsequences: true).count)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }
        for file in counted { try FileManager.default.removeItem(at: file.path) }
        return TelegramDiagnosticsClearReceipt(removedFileCount: counted.count, removedRowCount: counted.reduce(0) { $0 + $1.rows })
    }
}

extension TelegramBot {
    public func longPoll(
        token: String,
        offset: Int,
        timeoutSeconds: Int = 25,
        session: TelegramLongPollSession
    ) async throws -> TelegramPollResult {
        guard let url = _tgBuildBotURL(
            token: token,
            method: "getUpdates",
            queryItems: [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "timeout", value: String(timeoutSeconds)),
            ]
        ) else {
            throw TelegramBotError.invalidRequest
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = max(TimeInterval(timeoutSeconds) + 10, 35)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.current.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw TelegramBotError.underlying(String(describing: error))
        }
        let updates: [TelegramUpdate]
        do {
            updates = try TelegramPollLoop._tgValidateResponse(data, response: response,
                operation: "getUpdates", resultType: [TelegramUpdate].self).value
        } catch let failure as TelegramAPIFailure {
            if failure.httpStatus == 401 { throw TelegramBotError.notConfigured }
            if let status = failure.httpStatus, (500..<600).contains(status) {
                throw TelegramBotError.underlying("server status \(status)")
            }
            if failure.kind == .httpStatus, let status = failure.httpStatus {
                throw TelegramBotError.invalidResponse(status: status)
            }
            throw failure
        }
        guard updates.allSatisfy({ $0.updateId >= 0 && $0.nextOffset != nil }) else {
            throw TelegramBotError.underlying("telegram: invalid upstream update ID")
        }
        let nextOffset: Int
        nextOffset = updates.compactMap(\.nextOffset).max() ?? offset
        return TelegramPollResult(updates: updates, nextOffset: nextOffset)
    }
}
