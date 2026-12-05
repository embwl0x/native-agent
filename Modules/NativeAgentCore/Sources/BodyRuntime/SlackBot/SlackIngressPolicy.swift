import Foundation
import PersistenceCore
// Blueprint: | `SlackIngressPolicy.swift` | Slack channel, user and mention gates for incoming events. |

enum SlackIngressDenial: String, Sendable, Equatable {
    case allowlistEmpty = "allowlist_empty_fail_closed"
    case notAllowlisted = "not_allowlisted"
    case mentionRequired = "mention_required"
}

/// Reject unauthorized ingress before it becomes a turn; SecurityCenter rechecks the same union at effect time. Transport admission grants no tool or provider
/// authority.
public struct SlackIngressPolicy: Sendable, Equatable {
    public let allowedChannelIds: Set<String>
    public let allowedUserIds: Set<String>
    public let requireMention: Bool
    let botUserId: String?

    var isConfigured: Bool {
        !allowedChannelIds.isEmpty || !allowedUserIds.isEmpty
    }

    func denial(
        channelId: String,
        userId: String,
        eventType: String,
        channelType: String?,
        rawText: String
    ) -> SlackIngressDenial? {
        guard isConfigured else { return .allowlistEmpty }
        guard TransportAllowlist.SlackPolicy.allows(channelID: channelId, userID: userId, channels: allowedChannelIds, users: allowedUserIds) else {
            return .notAllowlisted
        }
        let normalizedType = channelType?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let direct = normalizedType == "im" || normalizedType == "app_home" || channelId.hasPrefix("D")
        guard requireMention, !direct else { return nil }
        if eventType == "app_mention" { return nil }
        guard let botUserId = botUserId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !botUserId.isEmpty,
              rawText.contains("<@\(botUserId)>") else {
            return .mentionRequired
        }
        return nil
    }
}
