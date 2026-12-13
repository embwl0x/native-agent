// Blueprint: | `SettingsSnapshotRefreshOutcome.swift` | Per-field settings snapshot refresh result |

struct SettingsSnapshotRefreshOutcome: Equatable, Sendable {
    static let filenames = Set(Field.allCases.map(\.rawValue))

    enum Field: String, CaseIterable, Sendable {
        case trustPolicy = "trust_policy.json"
        case personality = "personality.json"
        case connectors = "connectors.json"
        case health = "health.json"
        case faces = "faces.json"

        static let core = Set(allCases).subtracting([.faces])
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
