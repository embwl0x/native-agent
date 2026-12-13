// Blueprint: | `ProviderControlsRefreshOutcome.swift` | Checked provider controls refresh and its feedback |

enum ProviderControlsRefreshOutcome: Equatable, Sendable {
    case refreshed
    case partial
    case unavailable
    case superseded

    static let filenames: Set<String> = ["providers.json", SettingsSnapshotRefreshOutcome.Field.trustPolicy.rawValue, "model_preferences.json"]

    func feedbackMessage(damage: String?) -> String? {
        switch self {
        case .refreshed:
            damage
        case .partial:
            damage
                ?? "Couldn't fully refresh models. Some model settings are still downloading from iCloud. Try again in a moment."
        case .unavailable:
            damage
                ?? "Couldn't refresh models. Provider snapshots are still downloading from iCloud. Try again in a moment."
        case .superseded:
            "Couldn't refresh models because iCloud sync was reconfigured. Try again."
        }
    }
}
