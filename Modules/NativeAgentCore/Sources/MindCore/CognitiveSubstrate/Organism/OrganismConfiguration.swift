import Foundation
// Blueprint: | `OrganismConfiguration.swift` | Organism decay and sampling configuration |

public struct OrganismConfiguration: Sendable, Equatable {
    public var enabled: Bool
    public var metadataBounds: OrganismMetadataBounds
    public var diurnalClock: OrganismDiurnalClock?

    public init(
        enabled: Bool = false,
        metadataBounds: OrganismMetadataBounds = .defaults,
        diurnalClock: OrganismDiurnalClock? = nil
    ) {
        self.enabled = enabled
        self.metadataBounds = metadataBounds
        self.diurnalClock = diurnalClock
    }

    public static let disabled = OrganismConfiguration(enabled: false)
    public static let enabled = OrganismConfiguration(enabled: true)
}

// Shared quiet_hours supplies the only diurnal window; without it there is no clock.
