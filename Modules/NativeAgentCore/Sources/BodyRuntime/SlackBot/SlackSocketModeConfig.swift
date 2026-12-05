import Foundation
import SenseCore
import PersistenceCore
import DeskCore
// Blueprint: | `SlackSocketModeConfig.swift` | Checked Slack socket configuration and current transport authority. |

public struct SlackSocketModeConfig: Sendable, Equatable {
    let botToken: String
    let appToken: String
    let botUserId: String?
    let teamId: String?
    let enabled: Bool
    // TransportAllowlist owns the checked channel/user policy. Empty is never open.
    let allowedChannelIds: Set<String>
    let allowedUserIds: Set<String>
    let requireMention: Bool

    var ingressPolicy: SlackIngressPolicy {
        SlackIngressPolicy(
            allowedChannelIds: allowedChannelIds,
            allowedUserIds: allowedUserIds,
            requireMention: requireMention,
            botUserId: botUserId
        )
    }

    public static func loadIngressPolicy(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> SlackIngressPolicy {
        ingressPolicy(try TransportAllowlist.slackPolicy(dataRoot: dataRoot))
    }

    private static func ingressPolicy(_ policy: TransportAllowlist.SlackPolicy) -> SlackIngressPolicy {
        return SlackIngressPolicy(
            allowedChannelIds: policy.allowlist.chatIds,
            allowedUserIds: policy.allowlist.userIds,
            requireMention: policy.requireMention,
            botUserId: policy.botUserId
        )
    }

    /// Nil when Slack is not connected; throws when its tokens could not be read, which is a fault, never "not connected".
    static func load(dataRoot: URL = PersistenceCore.defaultDataRoot()) throws -> SlackSocketModeConfig? {
        try SlackCredentials.withSnapshot(dataRoot: dataRoot) {
            try loadSnapshot(dataRoot: dataRoot)
        }
    }

    private static func loadSnapshot(dataRoot: URL) throws -> SlackSocketModeConfig? {
        let policy = try TransportAllowlist.slackPolicy(dataRoot: dataRoot)
        let ingress = ingressPolicy(policy)
        let botToken = try SlackCredentials.read(.bot, dataRoot: dataRoot)
        let appToken = try SlackCredentials.read(.app, dataRoot: dataRoot)
        guard let botToken, !botToken.isEmpty,
              let appToken, !appToken.isEmpty else {
            return nil
        }
        return SlackSocketModeConfig(
            botToken: botToken,
            appToken: appToken,
            botUserId: ingress.botUserId,
            teamId: policy.teamId,
            enabled: policy.socketModeEnabled,
            allowedChannelIds: ingress.allowedChannelIds,
            allowedUserIds: ingress.allowedUserIds,
            requireMention: ingress.requireMention
        )
    }

    public static func socketModeSwitchedOff(dataRoot: URL) throws -> Bool {
        try !TransportAllowlist.slackPolicy(dataRoot: dataRoot).socketModeEnabled
    }

}
