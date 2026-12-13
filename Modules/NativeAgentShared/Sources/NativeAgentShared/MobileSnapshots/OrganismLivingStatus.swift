import Foundation

// Blueprint: | `OrganismLivingStatus.swift` | `OrganismLivingStatusFile`: read-only body status; unavailable stays explicit |

public enum OrganismLivingStatusAvailability: String, Codable, Hashable, Sendable {
    case live
    case disabled
    case unavailable
}
public struct OrganismLivingStatusFile: Codable, Hashable, Sendable {
    public var generatedAt: Date
    public var enabled: Bool
    public var posture: String
    public var bodyLine: String?
    public var behaviorLine: String
    public var needsUser: Bool
    public var needsAttention: Bool?
    public var signalCount: Int
    public var lastSignalAt: Date?
    public var body: OrganismLivingBodyFile
    public var counters: OrganismLivingCountersFile
    public var availability: OrganismLivingStatusAvailability
    public var unavailableReason: String?

    public var availabilityState: OrganismLivingStatusAvailability {
        availability
    }

    public init(
        generatedAt: Date,
        enabled: Bool,
        posture: String,
        bodyLine: String?,
        behaviorLine: String,
        needsUser: Bool,
        needsAttention: Bool?,
        signalCount: Int,
        lastSignalAt: Date?,
        body: OrganismLivingBodyFile,
        counters: OrganismLivingCountersFile,
        availability: OrganismLivingStatusAvailability,
        unavailableReason: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.enabled = enabled
        self.posture = posture
        self.bodyLine = bodyLine
        self.behaviorLine = behaviorLine
        self.needsUser = needsUser
        self.needsAttention = needsAttention
        self.signalCount = signalCount
        self.lastSignalAt = lastSignalAt
        self.body = body
        self.counters = counters
        self.availability = availability
        self.unavailableReason = unavailableReason
    }

    public mutating func markUnavailable(reason: String) {
        availability = .unavailable
        unavailableReason = reason
    }
}

public struct OrganismLivingBodyFile: Codable, Hashable, Sendable {
    public var macAwake: Bool
    public var iPhoneReachable: Bool
    public var providersHealthy: Bool
    public var memoryHealthy: Bool
    public var dreamHealthy: Bool
    public var toolHandsAvailable: Bool
    public var approvalChannelsOpen: Bool
    public var notificationPathHealthy: Bool?
    public var resourcePressure: String

    public init(
        macAwake: Bool,
        iPhoneReachable: Bool,
        providersHealthy: Bool,
        memoryHealthy: Bool,
        dreamHealthy: Bool,
        toolHandsAvailable: Bool,
        approvalChannelsOpen: Bool,
        notificationPathHealthy: Bool?,
        resourcePressure: String
    ) {
        self.macAwake = macAwake
        self.iPhoneReachable = iPhoneReachable
        self.providersHealthy = providersHealthy
        self.memoryHealthy = memoryHealthy
        self.dreamHealthy = dreamHealthy
        self.toolHandsAvailable = toolHandsAvailable
        self.approvalChannelsOpen = approvalChannelsOpen
        self.notificationPathHealthy = notificationPathHealthy
        self.resourcePressure = resourcePressure
    }
}

public struct OrganismLivingCountersFile: Codable, Hashable, Sendable {
    public var fieldNodes: Int
    public var pendingPredictions: Int
    public var dreamRepairs: Int

    public init(
        fieldNodes: Int,
        pendingPredictions: Int,
        dreamRepairs: Int
    ) {
        self.fieldNodes = fieldNodes
        self.pendingPredictions = pendingPredictions
        self.dreamRepairs = dreamRepairs
    }
}
