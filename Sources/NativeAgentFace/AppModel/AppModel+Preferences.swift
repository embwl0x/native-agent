import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+Preferences.swift` | Preferences as the window reads and sets them: how the window looks shows the user's latest choice at once and saves it in order, keeping it with the reason when a save fails; every other setting shows only what is saved |

@MainActor
extension AppModel {
    private static let looks: Set<String> = [
        SimpleViewMode.key, WorkPaneSnapshot.Preferences.sidebarsHiddenKey, WorkPaneSnapshot.Preferences.widthKey,
        "uiMoodTint",
    ]

    func facePreference<Value: FacePreferenceScalar>(_ key: String, as: Value.Type) -> Value? {
        if let chosen = lookEdits[key].flatMap({ Value.read($0.value) }) { return chosen }
        return face.slot(.settings).select("preference.value:\(key)", as: SettingsFace.self) { $0?.preferences[key].flatMap(Value.read) }
    }

    var preferencesAreRead: Bool {
        face.slot(.settings).select("preference.read", as: SettingsFace.self) { $0?.hasReadPreferences == true }
    }

    func preferenceIssue(_ key: String) -> String? {
        lookEdits[key]?.issue ?? face.slot(.settings).select("preference.issue:\(key)", as: SettingsFace.self) { $0?.preferenceIssues[key] }
    }

    func retryPreference(_ key: String) {
        if let edit = lookEdits[key], edit.issue != nil { setFacePreference(edit.value, for: key) }
    }

    func putBackPreference(_ key: String) {
        if lookEdits[key]?.issue != nil { lookEdits[key] = nil }
    }

    func setFacePreference(_ value: PartFace.Value, for key: String) {
        let action = value == .null ? "restore the setting's default" : "save the setting"
        let save: @MainActor () async throws -> PartFace.Value = { [client, systemToasts] in
            do { return try await client.act(.setPreference(key: key, value: value)).checkedCommit().value }
            catch {
                systemToasts.push(error: FaceActionFeedback.message(error, action: action))
                throw error
            }
        }
        if Self.looks.contains(key) {
            return hold(value, in: \.lookEdits, for: key, action: action, reads: { [weak self] in self?.savedPreference(key) }, save: save)
        }
        let earlier = preferenceSaves[key]
        preferenceSaves[key] = Task { @MainActor in
            await earlier?.value
            _ = try? await save()
        }
    }

    private func savedPreference(_ key: String) -> PartFace.Value? {
        face.slot(.settings).select("preference.saved:\(key)", as: SettingsFace.self) { $0?.preferences[key] }
    }
}
