import Foundation
// Blueprint: | `TelegramBotError.swift` | Telegram request and transport failure wording. |

public enum TelegramBotError: Error, LocalizedError {
    case invalidRequest
    case notConfigured
    case invalidResponse(status: Int)
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRequest: return """
            telegram_request_invalid: Request or destination is invalid. Check the request fields and allowed destination in \
            Telegram setup.
            """
        case .notConfigured: return "telegram_not_configured: Bot token or destination is missing. Set both in Telegram setup."
        case .invalidResponse(let s): return """
            telegram_http_failed: Transport returned HTTP \(s). Inspect Telegram connection status and the delivery receipt \
            before resending.
            """
        case .underlying(let m): return "telegram: \(m)"
        }
    }
}
