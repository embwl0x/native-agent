import Foundation
// Blueprint: | `OrganismBodyRead.swift` | Frozen read of typed body beliefs |

public struct OrganismBodyRead: Sendable, Equatable {
    public var macAwake: Bool?
    public var iPhoneStaleAfter: TimeInterval
    /// Exact configuration/credential availability. This is not path health: a configured provider can still be stale, failing, or unobserved.
    public var providersAvailable: Bool?
    public var providerPathBelief: ProviderPathEstimate?
    public var peerPresenceBelief: PeerPresenceBelief?
    public var notificationDeliveryBelief: NotificationDeliveryBelief?
    public var memoryIntegrityReading: MemoryIntegrityReading?
    public var dreamIntegrityReading: DreamIntegrityReading?
    public var toolCapabilityReading: ToolCapabilityReading?
    public var approvalPathReading: ApprovalPathReading?
    public var resourcePressureReading: ResourcePressureReading?

    public init(
        macAwake: Bool? = nil,
        iPhoneStaleAfter: TimeInterval = 60 * 60 * 36,
        providersAvailable: Bool? = nil,
        providerPathBelief: ProviderPathEstimate? = nil,
        peerPresenceBelief: PeerPresenceBelief? = nil,
        notificationDeliveryBelief: NotificationDeliveryBelief? = nil,
        memoryIntegrityReading: MemoryIntegrityReading? = nil,
        dreamIntegrityReading: DreamIntegrityReading? = nil,
        toolCapabilityReading: ToolCapabilityReading? = nil,
        approvalPathReading: ApprovalPathReading? = nil,
        resourcePressureReading: ResourcePressureReading? = nil
    ) {
        self.macAwake = macAwake
        self.iPhoneStaleAfter = max(0, iPhoneStaleAfter)
        self.providersAvailable = providersAvailable
        self.providerPathBelief = providerPathBelief
        self.peerPresenceBelief = peerPresenceBelief
        self.notificationDeliveryBelief = notificationDeliveryBelief
        self.memoryIntegrityReading = memoryIntegrityReading
        self.dreamIntegrityReading = dreamIntegrityReading
        self.toolCapabilityReading = toolCapabilityReading
        self.approvalPathReading = approvalPathReading
        self.resourcePressureReading = resourcePressureReading
    }
}
