import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SenseEntry.swift` | `SenseEntry`: a sense as every action that reads, switches or drops one answers it; `SenseVersions`: its selected version and the ones kept |

public struct SenseEntry: DoorThing {
    public static let kind = "sense"

    public struct Reach: Codable, Sendable {
        public let readPaths: [String]
        public let hosts: [String]
        public let apps: [String]?
    }

    public let id: String
    public let corner: String
    public let cornerName: String
    public let version: Int
    public let senseStatus: String
    public let unavailableReason: String?
    public let disabledBy: String?
    public let origin: String
    public let language: String
    public let mode: String
    public let verbs: [String]
    public let reach: Reach
    public let candidateDigest: String?
    public let grownBecause: String?
    public let createdAt: String?
    public let enabledAt: String?
    public let lastUsedAt: String?
    public let uses: Int
    public let corrections: Int
    public let growthCostUsd: Double?
    public var detail: String?

    public init(_ record: SenseRecord, detail: String? = nil) {
        id = record.id
        corner = record.corner.key
        cornerName = record.corner.surfaceName
        version = record.version
        senseStatus = record.status.rawValue
        unavailableReason = record.unavailableReason
        disabledBy = record.disabledBy
        origin = record.origin.rawValue
        language = record.language.rawValue
        mode = record.mode.rawValue
        verbs = record.verbs
        reach = Reach(readPaths: record.reach.readPaths, hosts: record.reach.hosts, apps: record.reach.apps)
        candidateDigest = record.candidateDigest
        grownBecause = record.grownBecause
        createdAt = record.createdAt.map { NativeTimestampFormat.plainZulu($0) }
        enabledAt = record.enabledAt.map { NativeTimestampFormat.plainZulu($0) }
        lastUsedAt = record.lastUsedAt.map { NativeTimestampFormat.plainZulu($0) }
        uses = record.uses
        corrections = record.corrections
        growthCostUsd = record.growthCostUSD
        self.detail = detail
    }
}

public struct SenseVersions: DoorAnswer {
    public let current: SenseEntry
    public let version: String
    public let versions: [SenseEntry]
}
