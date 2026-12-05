import Foundation
// Blueprint: | `BodySchema.swift` | Typed body schema, resource pressure and persisted codec |

public enum OrganismResourcePressure: String, Codable, Sendable, Equatable, CaseIterable {
    case nominal
    case elevated
    case high
    case critical
}

public struct BodySchema: Codable, Sendable, Equatable {
    public var macAwake: Bool
    public var iPhoneReachable: Bool
    public var providersHealthy: Bool
    public var providersAvailable: Bool
    /// Typed provider reads carry uncertainty; absent reads retain exact body-sample fields without granting provider-selection authority.
    public var providerPathBelief: ProviderPathEstimate?
    /// Transient domain-owned reads. They are rebuilt from canonical evidence after restart and intentionally omitted from organism persistence.
    public var peerPresenceBelief: PeerPresenceBelief?
    public var notificationDeliveryBelief: NotificationDeliveryBelief?
    public var memoryIntegrityReading: MemoryIntegrityReading?
    public var dreamIntegrityReading: DreamIntegrityReading?
    public var toolCapabilityReading: ToolCapabilityReading?
    /// Transient projection of canonical tool receipts; absent evidence makes no recovery claim.
    public var handPain: [OrganismHandPain] = []
    public var approvalPathReading: ApprovalPathReading?
    public var resourcePressureReading: ResourcePressureReading?
    public var memoryHealthy: Bool
    public var dreamHealthy: Bool
    public var toolHandsAvailable: Bool
    public var approvalChannelsOpen: Bool
    /// Delivery evidence only; nil means no current delivery verdict.
    public var notificationPathHealthy: Bool?
    public var resourcePressure: OrganismResourcePressure

    public init(
        macAwake: Bool = true,
        iPhoneReachable: Bool = false,
        providersHealthy: Bool = true,
        providersAvailable: Bool = true,
        providerPathBelief: ProviderPathEstimate? = nil,
        peerPresenceBelief: PeerPresenceBelief? = nil,
        notificationDeliveryBelief: NotificationDeliveryBelief? = nil,
        memoryIntegrityReading: MemoryIntegrityReading? = nil,
        dreamIntegrityReading: DreamIntegrityReading? = nil,
        toolCapabilityReading: ToolCapabilityReading? = nil,
        approvalPathReading: ApprovalPathReading? = nil,
        resourcePressureReading: ResourcePressureReading? = nil,
        memoryHealthy: Bool = true,
        dreamHealthy: Bool = true,
        toolHandsAvailable: Bool = true,
        approvalChannelsOpen: Bool = true,
        notificationPathHealthy: Bool? = nil,
        resourcePressure: OrganismResourcePressure = .nominal
    ) {
        self.macAwake = macAwake
        self.iPhoneReachable = iPhoneReachable
        self.providersHealthy = providersHealthy
        self.providersAvailable = providersAvailable
        self.providerPathBelief = providerPathBelief
        self.peerPresenceBelief = peerPresenceBelief
        self.notificationDeliveryBelief = notificationDeliveryBelief
        self.memoryIntegrityReading = memoryIntegrityReading
        self.dreamIntegrityReading = dreamIntegrityReading
        self.toolCapabilityReading = toolCapabilityReading
        self.approvalPathReading = approvalPathReading
        self.resourcePressureReading = resourcePressureReading
        self.memoryHealthy = memoryHealthy
        self.dreamHealthy = dreamHealthy
        self.toolHandsAvailable = toolHandsAvailable
        self.approvalChannelsOpen = approvalChannelsOpen
        self.notificationPathHealthy = notificationPathHealthy
        self.resourcePressure = resourcePressure
    }

    public static let neutral = BodySchema()

    public var compatibilityIsNeutral: Bool {
        macAwake
            && !iPhoneReachable
            && providersHealthy
            && providersAvailable
            && memoryHealthy
            && dreamHealthy
            && toolHandsAvailable
            && approvalChannelsOpen
            && notificationPathHealthy != false
            && resourcePressure == .nominal
    }

    /// Persist exact body facts only; rebuild uncertain domain reads from their canonical owners after restart.
    private enum CodingKeys: String, CodingKey {
        case macAwake, iPhoneReachable, providersHealthy, providersAvailable, memoryHealthy
        case dreamHealthy, toolHandsAvailable, approvalChannelsOpen
        case notificationPathHealthy, resourcePressure
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            macAwake: try container.decode(Bool.self, forKey: .macAwake),
            iPhoneReachable: try container.decode(Bool.self, forKey: .iPhoneReachable),
            providersHealthy: try container.decode(Bool.self, forKey: .providersHealthy),
            providersAvailable: try container.decode(Bool.self, forKey: .providersAvailable),
            providerPathBelief: nil,
            peerPresenceBelief: nil,
            notificationDeliveryBelief: nil,
            memoryIntegrityReading: nil,
            dreamIntegrityReading: nil,
            toolCapabilityReading: nil,
            approvalPathReading: nil,
            resourcePressureReading: nil,
            memoryHealthy: try container.decode(Bool.self, forKey: .memoryHealthy),
            dreamHealthy: try container.decode(Bool.self, forKey: .dreamHealthy),
            toolHandsAvailable: try container.decode(Bool.self, forKey: .toolHandsAvailable),
            approvalChannelsOpen: try container.decode(Bool.self, forKey: .approvalChannelsOpen),
            notificationPathHealthy: try container.decodeIfPresent(Bool.self, forKey: .notificationPathHealthy),
            resourcePressure: try container.decode(OrganismResourcePressure.self, forKey: .resourcePressure)
        )
    }
}
