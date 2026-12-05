import Foundation
// Blueprint: | `OrganismBodySchemaSampler.swift` | Projects whole-body state from typed observations |

public enum OrganismBodySchemaSampler {
    public static func bodySchema(
        from read: OrganismBodyRead,
        previous: BodySchema = .neutral,
        now: Date
    ) -> BodySchema {
        var body = previous
        if let macAwake = read.macAwake {
            body.macAwake = macAwake
        }
        if let peerPresenceBelief = read.peerPresenceBelief {
            body.peerPresenceBelief = peerPresenceBelief
            body.iPhoneReachable = peerPresenceBelief.compatibilityReachable
        }
        if let providersAvailable = read.providersAvailable {
            body.providersAvailable = providersAvailable
            if !providersAvailable {
                body.providerPathBelief = nil
                body.providersHealthy = false
            }
        }
        if let belief = read.providerPathBelief {
            body.providerPathBelief = belief
            if let providersHealthy = belief.bodySchemaProvidersHealthy {
                body.providersHealthy = providersHealthy
            } else if read.providersAvailable != nil {
                // A Boolean cannot express unknown; require informative lifecycle evidence before calling a path healthy.
                body.providersHealthy = false
            }
        }
        if let memoryIntegrityReading = read.memoryIntegrityReading {
            body.memoryIntegrityReading = memoryIntegrityReading
            // Unknown here is a store that read fine with its upkeep unproven: it reads healthy, so a failed read taken before the store
            // attached does not outlive the next good one.
            body.memoryHealthy = memoryIntegrityReading.compatibilityHealthy ?? true
        }
        if let dreamIntegrityReading = read.dreamIntegrityReading {
            body.dreamIntegrityReading = dreamIntegrityReading
            if let healthy = dreamIntegrityReading.compatibilityHealthy {
                body.dreamHealthy = healthy
            }
        }
        if let toolCapabilityReading = read.toolCapabilityReading {
            body.toolCapabilityReading = toolCapabilityReading
            if let available = toolCapabilityReading.compatibilityAvailable {
                body.toolHandsAvailable = available
            }
        }
        if let approvalPathReading = read.approvalPathReading {
            body.approvalPathReading = approvalPathReading
            if let open = approvalPathReading.compatibilityOpen {
                body.approvalChannelsOpen = open
            }
        }
        // No delivery evidence means unknown; persisted continuity and contact presence cannot attest delivery.
        body.notificationDeliveryBelief = read.notificationDeliveryBelief
        body.notificationPathHealthy = read.notificationDeliveryBelief?.compatibilityPathHealthy
        if let notificationDeliveryBelief = read.notificationDeliveryBelief {
            // Delivery freshness can describe a transport failure, not the device receipt.
            if notificationDeliveryBelief.deviceReceived,
               notificationDeliveryBelief.metrics.evidence.contains(where: {
                   $0.evidenceClass == .deviceProcessReceipt
                       && $0.receivedAt.timeIntervalSince(now) <= 5
                       && now.timeIntervalSince($0.receivedAt) <= read.iPhoneStaleAfter
               }) {
                body.iPhoneReachable = true
            }
        }
        if let resourcePressureReading = read.resourcePressureReading {
            body.resourcePressureReading = resourcePressureReading
            body.resourcePressure = resourcePressureReading.category
        }
        return body
    }
}
