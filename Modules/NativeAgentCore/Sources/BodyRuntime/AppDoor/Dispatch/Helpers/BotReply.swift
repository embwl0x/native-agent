import Foundation
import PersistenceCore
// Blueprint: | `BotReply.swift` | The saved reply every helper reply action answers and takes, the page of them, the files it saved and a queued run |

struct BotReply: DoorThing {
    static let kind = "reply"

    struct Link: Codable, Sendable {
        let url: String
        let datedAt: String
    }

    struct Artifact: Codable, Sendable {
        let name: String
        let path: String
        let type: String?
        let mime: String?
        let byteSize: Int?
    }

    struct Spend: Codable, Sendable {
        let tokens: Int?
        let seconds: Double
    }

    struct Saved: Codable, Sendable {
        struct File: Codable, Sendable {
            let index: Int
            let name: String
            var status: String? = nil
            var path: String? = nil
            var requestedPath: String? = nil
            var byteSize: Int? = nil
            var detail: String? = nil
            var error: String? = nil
            var cardID: String? = nil
        }

        let status: String
        let files: [File]
    }

    let id: String
    let botID: String
    var agentName: String? = nil
    var headline: String? = nil
    var answer: String? = nil
    var runStatus: String? = nil
    var detail: String? = nil
    var runAt: String? = nil
    var changedSinceLastGood: String? = nil
    var runHealth: String? = nil
    var coverage: ShelfCoverage? = nil
    var uncertainties: [String]? = nil
    var sourceLinks: [Link]? = nil
    var artifacts: [Artifact]? = nil
    var artifactsTruncated: Int? = nil
    var saved: Saved? = nil
    var sessionID: String? = nil
    var approvalID: String? = nil
    var model: String? = nil
    var spend: Spend? = nil
    var coverageStart: String? = nil
    var coverageEnd: String? = nil
    var briefVersion: Int? = nil
    var asked: Bool? = nil
    var scheduled: Bool? = nil
    var conditionMet: Bool? = nil
    var acknowledgeError: String? = nil
    var untrustedRemoteData: Bool? = nil
    var steeredBy: [String]? = nil

    init(id: UUID, bot: UUID, detail: String) {
        self.id = id.uuidString
        botID = bot.uuidString
        self.detail = detail
    }

    init(listed entry: ShelfEntry, headline: String, agentName: String?, changed: String) {
        id = entry.id.uuidString
        botID = entry.botId.uuidString
        self.agentName = agentName
        self.headline = headline
        runStatus = entry.runtimeStatus.wire
        runAt = NativeTimestampFormat.plainZulu(entry.runAt)
        changedSinceLastGood = changed
        runHealth = entry.completedWithIncompleteCoverage ? entry.runHealth.rawValue : nil
        coverage = entry.coverage
        sessionID = entry.sessionID ?? BotDefinition.sessionID(for: entry.botId)
    }

    init(asked entry: ShelfEntry) {
        id = entry.id.uuidString
        botID = entry.botId.uuidString
        answer = entry.actualReply
        runStatus = entry.runtimeStatus.wire
        detail = entry.runtimeStatus == .completed ? nil : entry.statusDetail ?? entry.uncertainties.first
        sessionID = entry.sessionID.flatMap { $0.isEmpty ? nil : $0 }
        approvalID = entry.approvalID.flatMap { $0.isEmpty ? nil : $0 }
        let made = entry.artifacts ?? []
        artifacts = made.isEmpty ? nil : made.prefix(8).map(Artifact.init)
        artifactsTruncated = made.count > 8 ? made.count - 8 : nil
    }

    init(opened entry: ShelfEntry, agentName: String?) {
        id = entry.id.uuidString
        botID = entry.botId.uuidString
        self.agentName = agentName
        headline = entry.headline
        answer = entry.actualReply
        runStatus = entry.runtimeStatus.wire
        detail = entry.statusDetail
        runAt = NativeTimestampFormat.plainZulu(entry.runAt)
        changedSinceLastGood = entry.changedSinceLastGood
        runHealth = entry.runHealth.rawValue
        coverage = entry.coverage
        uncertainties = entry.uncertainties.isEmpty ? nil : entry.uncertainties
        sourceLinks = entry.sourceLinks.isEmpty ? nil : entry.sourceLinks.map { .init(url: $0.url, datedAt: NativeTimestampFormat.plainZulu($0.datedAt)) }
        artifacts = entry.artifacts.flatMap { $0.isEmpty ? nil : $0.map(Artifact.init) }
        sessionID = entry.sessionID
        approvalID = entry.approvalID
        model = entry.model
        spend = .init(tokens: entry.spend.tokens, seconds: entry.spend.seconds)
        coverageStart = NativeTimestampFormat.plainZulu(entry.coverageStart)
        coverageEnd = NativeTimestampFormat.plainZulu(entry.coverageEnd)
        briefVersion = entry.briefVersion
        asked = entry.asked
        scheduled = entry.scheduled
        conditionMet = entry.conditionMet
    }

    mutating func steered(_ by: [String]?) {
        steeredBy = by
        untrustedRemoteData = by == nil ? nil : true
    }
}

extension BotReply.Artifact {
    init(_ made: BotArtifact) {
        self.init(name: made.name, path: made.path, type: made.type, mime: made.mime, byteSize: made.byteSize)
    }
}

extension BotRunStatus {
    var wire: String {
        switch self {
        case .waitingForApproval: "waiting_approval"
        case .waitingOnPerson: "waiting_on_you"
        default: rawValue
        }
    }
}

struct BotReplies: DoorAnswer {
    let entries: [BotReply]
    let hasMore: Bool
    let nextOffset: Int?
    let nextCursor: String?
    let truncated: Bool
    let partial: Bool
    let order: String
    let untrustedRemoteData: Bool?
    let steeredBy: [String]?
}

struct BotRun: DoorAnswer {
    struct Read: Codable, Sendable {
        struct Args: Codable, Sendable {
            let id: String
            let botID: String
        }

        let action: String
        let args: Args
    }

    let id: String
    let botID: String
    var agentName: String? = nil
    var automaticReturn: Bool? = nil
    var returnSession: String? = nil
    var detail: String
    let readWith: Read
    var conversationID: String? = nil
    var bookkeepingError: String? = nil

    init(run: UUID, bot: UUID, detail: String = "I’ll save the result on the helper’s shelf.") {
        id = run.uuidString
        botID = bot.uuidString
        self.detail = detail
        readWith = .init(action: "bot.reply", args: .init(id: id, botID: botID))
    }
}
