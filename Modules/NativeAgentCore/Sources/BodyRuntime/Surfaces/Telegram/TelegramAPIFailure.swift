import Foundation
import SenseCore
// Blueprint: | `TelegramAPIFailure.swift` | Telegram API failure evidence and known refusal classification. |

public struct TelegramAPIFailure: Error, LocalizedError, CustomStringConvertible, Sendable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        case httpStatus
        case rejected
        case malformedResponse
        case malformedResult
        case invalidDuration
    }

    public let kind: Kind
    public let operation: String
    public let httpStatus: Int?
    public let errorCode: Int?
    public let telegramDescription: String?
    public let parameters: TelegramAPIResponseParameters?

    public init(
        kind: Kind,
        operation: String,
        httpStatus: Int? = nil,
        errorCode: Int? = nil,
        telegramDescription: String? = nil,
        parameters: TelegramAPIResponseParameters? = nil
    ) {
        self.kind = kind
        self.operation = operation
        self.httpStatus = httpStatus
        self.errorCode = errorCode
        self.telegramDescription = telegramDescription
        self.parameters = parameters
    }

    public var errorDescription: String? {
        var detail = "telegram_\(kind.rawValue): \(operation)"
        if let httpStatus { detail += " (HTTP \(httpStatus))" }
        if let errorCode { detail += " [Telegram \(errorCode)]" }
        if let telegramDescription, !telegramDescription.isEmpty {
            detail += ": \(telegramDescription)"
        }
        if let retryAfter = requestedDelay {
            detail += " [retry_after=\(retryAfter)s]"
        }
        if let chatID = parameters?.migrateToChatId {
            detail += " [migrate_to_chat_id=\(chatID)]"
        }
        if let chatID = parameters?.migrateToChatId {
            detail += ". Update the destination to \(chatID) in Telegram setup."
        } else if let seconds = requestedDelay {
            detail += ". Wait \(seconds)s; inspect the Telegram delivery receipt before resending."
        } else if httpStatus == 401 || errorCode == 401 {
            detail += ". Replace the rejected bot token in Telegram setup."
        } else if httpStatus == 403 || errorCode == 403 {
            detail += ". Check the bot's access to this chat in Telegram."
        } else if kind == .malformedResponse || kind == .malformedResult {
            detail += ". Have the runtime owner inspect the \(operation) transport response; delivery is unconfirmed."
        } else {
            detail += ". Inspect the \(operation) request and Telegram delivery receipt before resending."
        }
        return detail
    }

    public var description: String { errorDescription ?? "telegram: \(operation) \(kind.rawValue)" }
}

extension TelegramAPIFailure {
    public static func isKnownNotDelivered(_ error: Error) -> Bool {
        if let failure = error as? TelegramAPIFailure { return failure.isKnownNotDelivered }
        guard let url = error as? URLError else { return false }
        return [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .internationalRoamingOff, .dataNotAllowed].contains(url.code)
    }

    var rateLimited: Bool { httpStatus == 429 || errorCode == 429 }

    private var requestedDelay: Int? {
        guard let seconds = parameters?.retryAfter, seconds > 0 else { return nil }
        return seconds
    }

    var retryAfter: TimeInterval? { rateLimited ? requestedDelay.map { TimeInterval($0) } : nil }

    var refusesFile: Bool {
        httpStatus == errorCode && [400, 413].contains(errorCode) && !namesChat
    }

    var refusesChat: Bool { isKnownNotDelivered && (namesChat || ![400, 413].contains(errorCode ?? httpStatus)) }

    private var namesChat: Bool { parameters?.migrateToChatId != nil || parameters?.retryAfter != nil }

    var messageIsGone: Bool {
        guard let words = telegramDescription else { return false }
        return ["message to edit not found", "message to delete not found", "message can't be edited", "chat not found"]
            .contains { words.localizedCaseInsensitiveContains($0) }
    }

    public var isKnownNotDelivered: Bool {
        switch kind {
        case .rejected, .invalidDuration: return true
        case .httpStatus: return httpStatus.map { (400..<500).contains($0) } ?? false
        case .malformedResponse, .malformedResult: return false
        }
    }
}

func _tgPreview(_ text: String?, limit: Int = 240) -> String? {
    guard let text else { return nil }
    let trimmed = TurnTraceRedactor.redactText(text.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !trimmed.isEmpty else { return nil }
    if trimmed.count <= limit { return trimmed }
    return String(trimmed.prefix(limit)) + "..."
}
