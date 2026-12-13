import Foundation
import PersistenceCore

// Blueprint: | `OrganismCaringEvent.swift` | `OrganismCaringEvent`: rolling encounters and once-per-encounter dosing |

public enum OrganismCaringEvent {
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case caredFor
        case roomMade
        case needMet
        case repair
    }

    public static let dose = 0.10

    public static let retellingSurfaces: Set<String> = [
        "bot",
        "bridge",
        "reflection",
        "dream",
        "rem",
        "studio_wander",
        "observatory",
    ]

    public static func surfaceMayDose(
        _ surface: String?,
        ignoring: Set<String> = []
    ) -> Bool {
        guard let surface else { return true }
        let normalized = surface
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        guard !normalized.isEmpty else { return true }
        return !retellingSurfaces.subtracting(ignoring).contains(normalized)
    }

    public struct Reading: Sendable, Equatable {
        public let kind: Kind
        public let session: String
        public let turn: String
        public let at: Date
        public init(kind: Kind, session: String, turn: String, at: Date) {
            self.kind = kind
            self.session = session
            self.turn = turn
            self.at = at
        }
    }

    public static let recentDoseCap = 6


    public static let encounterWindow: TimeInterval = 30 * 60

    public static let relayEncounterWindow: TimeInterval = 6 * 3_600

    public struct Encounter: Codable, Sendable, Equatable {
        public var lastCaringTurnAt: Date?
        public var recentDoses: [CaringAppraisalRequest.RecentEncounter]?

        public init(lastCaringTurnAt: Date? = nil,
                    recentDoses: [CaringAppraisalRequest.RecentEncounter]? = nil) {
            self.lastCaringTurnAt = lastCaringTurnAt
            self.recentDoses = recentDoses
        }

        public static let empty = Encounter()

        public func opensNewEncounter(
            at moment: Date,
            window: TimeInterval = OrganismCaringEvent.encounterWindow
        ) -> Bool {
            guard let last = lastCaringTurnAt else { return true }
            let since = moment.timeIntervalSince(last)
            guard since >= 0 else { return false }
            return since >= window
        }

        public mutating func extend(to moment: Date) {
            guard let last = lastCaringTurnAt else {
                lastCaringTurnAt = moment
                return
            }
            lastCaringTurnAt = max(last, moment)
        }
    }
}

public enum OrganismCaringEventOutcome: String, Sendable, Equatable {
    case refused
    case forgotten
    case coalesced
    case dosed
}

public struct OrganismTurnFold: Sendable {
    let stamp: CognitiveFoldStamp
    public var epoch: UInt64
    public var caring: OrganismCaringEvent.Reading?
    public var caringWindow: TimeInterval
    public var caringWhy: String
    public var reaction: SomaticSignal?
    public var correctionConfidence: Double
    package init(stamp: CognitiveFoldStamp, epoch: UInt64, caring: OrganismCaringEvent.Reading? = nil,
                 caringWindow: TimeInterval = OrganismCaringEvent.encounterWindow, caringWhy: String = "",
                 reaction: SomaticSignal? = nil, correctionConfidence: Double = 0) {
        self.stamp = stamp
        self.epoch = epoch
        self.caring = caring
        self.caringWindow = caringWindow
        self.caringWhy = caringWhy
        self.reaction = reaction
        self.correctionConfidence = correctionConfidence
    }

    public var isEmpty: Bool { caring == nil && reaction == nil }
}

public enum OrganismTurnFoldOutcome: Sendable, Equatable {
    case refused
    case forgotten
    case alreadyLived
    case lived(caring: OrganismCaringEventOutcome?)
}
