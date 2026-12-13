import PersistenceCore
// Blueprint: | `SlackPolicy+Membership.swift` | Exact Slack channel-or-requester membership across ingress and delivery. |

extension TransportAllowlist.SlackPolicy {
    static func allows(channelID: String, userID: String?, channels: Set<String>, users: Set<String>) -> Bool {
        channels.contains(channelID) || userID.map(users.contains) == true
    }

    func permitsReply(to inbound: SlackInboundMessage) -> Bool {
        (teamId == nil || teamId == inbound.teamId)
            && Self.allows(channelID: inbound.channelId, userID: inbound.userId, channels: allowlist.chatIds, users: allowlist.userIds)
    }
}
