import Foundation
import NativeAgentShared
// Blueprint: | `ShelfEntry.swift` | Durable helper results, scheduled observations, provenance, spend and private brief destination |

public enum ShelfRunHealth: String, Codable, Sendable {
    case ok, nothingNew, partial, failed
}

public struct ShelfSourceLink: Codable, Equatable, Sendable {
    public var url: String
    public var datedAt: Date
    public init(url: String, datedAt: Date) { self.url = url; self.datedAt = datedAt }
}

public struct ShelfSpend: Codable, Equatable, Sendable {
    public var tokens: Int?
    public var seconds: TimeInterval
    public init(tokens: Int?, seconds: TimeInterval) { self.tokens = tokens; self.seconds = seconds }
}

public struct ShelfEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let botId: UUID
    public let briefVersion: Int
    public let runAt: Date
    public let coverageStart: Date
    public let coverageEnd: Date
    public let headline: String
    public let findings: String
    public let changedSinceLastGood: String
    public let sourceLinks: [ShelfSourceLink]
    public let uncertainties: [String]
    public let runHealth: ShelfRunHealth
    public let spend: ShelfSpend
    public var reply: String? = nil
    public var artifacts: [BotArtifact]? = nil
    public var status: BotRunStatus? = nil
    public var statusDetail: String? = nil
    public var sessionID: String? = nil
    public var model: String? = nil
    public var approvalID: String? = nil
    public var asked: Bool? = nil
    public var scheduled: Bool? = nil
    public var coverageComplete: Bool? = nil
    public var conditionMet: Bool? = nil
    public var conditionNotificationTitle: String? = nil
    struct AgentBrief: Codable, Equatable, Sendable {
        let name: String
        let access: ICloudChatFileAccessPolicy.Ceiling
    }
    var agentBrief: AgentBrief?
    public var sources: [String]? = nil
    public var actualReply: String { reply ?? findings }
    public var runtimeStatus: BotRunStatus { status ?? (runHealth == .failed ? .failed : runHealth == .partial ? .interrupted : .completed) }
    var completedWithIncompleteCoverage: Bool { runtimeStatus == .completed && runHealth == .partial }


    public init(id: UUID = UUID(), botId: UUID, briefVersion: Int, runAt: Date,
                coverageStart: Date, coverageEnd: Date, headline: String, findings: String,
                changedSinceLastGood: String, sourceLinks: [ShelfSourceLink] = [],
                uncertainties: [String] = [], runHealth: ShelfRunHealth, spend: ShelfSpend) {
        self.id = id; self.botId = botId; self.briefVersion = briefVersion
        self.runAt = runAt; self.coverageStart = coverageStart; self.coverageEnd = coverageEnd
        self.headline = headline; self.findings = findings
        self.changedSinceLastGood = changedSinceLastGood; self.sourceLinks = sourceLinks
        self.uncertainties = uncertainties; self.runHealth = runHealth; self.spend = spend
    }
}
