import PersistenceCore
// Blueprint: | `SlackPolicy+Membership.swift` | Exact Slack channel-or-requester membership across ingress and delivery. |

extension TransportAllowlist.SlackPolicy {
    static func allows(channelID: String, userID: String?, channels: Set<String>, users: Set<String>) -> Bool {
        channels.contains(channelID) || userID.map(users.contains) == true
    }
}
