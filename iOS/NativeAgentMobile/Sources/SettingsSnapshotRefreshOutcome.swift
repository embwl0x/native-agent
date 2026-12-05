// Blueprint: | `SettingsSnapshotRefreshOutcome.swift` | Per-field settings snapshot refresh result |

struct SettingsSnapshotRefreshOutcome: Equatable, Sendable {
    static let filenames: Set<String> = ["trust_policy.json", "personality.json", "connectors.json", "health.json", "faces.json"]

    enum Field: CaseIterable, Hashable, Sendable {
        case trustPolicy, personality, connectors, health, faces
    }

    enum State: Equatable, Sendable {
        case refreshed, partial, unavailable, superseded
    }

    var availableFields: Set<Field>
    var wasSuperseded = false
    var damage: String? = nil

    var state: State {
        if wasSuperseded { return .superseded }
        if availableFields.count == Field.allCases.count { return .refreshed }
        return availableFields.isEmpty ? .unavailable : .partial
    }

    var feedbackMessage: String? {
        switch state {
        case .refreshed:
            damage
        case .partial:
            damage ?? "Some Settings snapshots are still downloading from iCloud."
        case .unavailable:
            damage ?? "Settings snapshots are still downloading from iCloud. Try again in a moment."
        case .superseded:
            "Settings refresh was interrupted by an iCloud reconfiguration. Try again."
        }
    }
}
