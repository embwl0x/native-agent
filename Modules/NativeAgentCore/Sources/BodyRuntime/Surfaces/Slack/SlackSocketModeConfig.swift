import Foundation
import SenseCore
import PersistenceCore
import DeskCore
// Blueprint: | `SlackSocketModeConfig.swift` | Checked Slack socket configuration and current transport authority. |

public struct SlackSocketModeConfig: Sendable, Equatable {
    let botToken: String
    let appToken: String
    let teamId: String?
    let enabled: Bool
    let ingressPolicy: SlackIngressPolicy

    var botUserId: String? { ingressPolicy.botUserId }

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

    static func load(dataRoot: URL = PersistenceCore.defaultDataRoot()) throws -> SlackSocketModeConfig? {
        try SlackCredentials.withSnapshot(dataRoot: dataRoot) {
            try loadSnapshot(dataRoot: dataRoot)
        }
    }

    private static func loadSnapshot(dataRoot: URL) throws -> SlackSocketModeConfig? {
        let policy = try TransportAllowlist.slackPolicy(dataRoot: dataRoot)
        let botToken = try SlackCredentials.read(.bot, dataRoot: dataRoot)
        let appToken = try SlackCredentials.read(.app, dataRoot: dataRoot)
        guard let botToken, !botToken.isEmpty,
              let appToken, !appToken.isEmpty else {
            return nil
        }
        return SlackSocketModeConfig(
            botToken: botToken,
            appToken: appToken,
            teamId: policy.teamId,
            enabled: policy.socketModeEnabled,
            ingressPolicy: ingressPolicy(policy)
        )
    }

    public static func socketModeSwitchedOff(dataRoot: URL) throws -> Bool {
        try !TransportAllowlist.slackPolicy(dataRoot: dataRoot).socketModeEnabled
    }

}
