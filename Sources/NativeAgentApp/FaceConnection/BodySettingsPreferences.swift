import AppKit
import CoreFoundation
import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `BodySettingsPreferences.swift` | Body dispatcher preference projection and declaration reads; a publish names the keys that changed to the Settings page |

@MainActor
enum BodySettingsPreferences {
    private static var preferenceKeys: Set<String> = []
    private static let preferenceRead = LatestRead()
    private static var publishedPreferences: PreferenceReading?

    static var declaredPreferences: [String: PartFace.Value] {
        let declared: [String: PartFace.Value] = [
         SimpleViewMode.key: .string(SimpleViewMode.simple), HazeColor.key: .string(HazeColor.defaultValue.rawValue),
         AppearanceController.preferenceKey: .bool(true),
         "voiceAutoRead": .bool(false),
         ShotgunController.enabledKey: .bool(true),
         ShotgunShortcut.storageKey: .string(ShotgunShortcut.defaultValue.rawValue), MoodTintPreference.key: .bool(true),
         OwnWork.key: .string(OwnWork.whenever.rawValue), "cognitiveSubstrateEnabled": .bool(true), "chatFileAccess": .string("auto"),
         WindowFollowsPreference.key: .bool(true), GlassLook.key: .string(GlassLook.standardWord)]
        return declared.merging(WorkPaneSnapshot.Preferences.bodyDefaults) { _, paneDefault in paneDefault }
    }

    static func reconcileComposer(_ engine: NativeAgentEngine) async {
        let key = ShotgunController.enabledKey
        let current = await readPreferences([key], declared: declaredPreferences)
        if current.values[key] != publishedPreferences?.values[key] || current.issues[key] != publishedPreferences?.issues[key] {
            await publishPreferences(engine: engine, keys: [key])
        }
    }

    @discardableResult
    static func refreshPreferences(engine: NativeAgentEngine, keys: [String] = []) async throws -> [String: PartFace.Value] {
        let values = await publishPreferences(engine: engine, keys: keys)
        try await engine.settingsFeed.deliverFaces()
        return values
    }

    @discardableResult
    static func publishPreferences(engine: NativeAgentEngine, keys: [String]) async -> [String: PartFace.Value] {
        preferenceKeys.formUnion(keys)
        let declared = declaredPreferences
        let keys = preferenceKeys.union(declared.keys)
        let feed = engine.settingsFeed
        var changed: Set<String> = []
        let reading = await preferenceRead.read({ await readPreferences(keys, declared: declared) }, publish: { reading in
            guard reading != publishedPreferences else { return }
            let held = publishedPreferences ?? .init()
            changed = keys.filter { held.values[$0] != reading.values[$0] || held.issues[$0] != reading.issues[$0] }
            publishedPreferences = reading
            feed.updatePreferences(reading.values, issues: reading.issues, declared: declared)
        })
        await engine.settingsChanged(changed)
        return reading.values
    }

    private struct PreferenceReading: Equatable, Sendable {
        var values: [String: PartFace.Value] = [:]
        var issues: [String: String] = [:]
    }

    @concurrent private static func readPreferences(_ keys: Set<String>, declared: [String: PartFace.Value]) async -> PreferenceReading {
        var reading = PreferenceReading()
        for key in keys {
            guard let saved = UserDefaults.standard.object(forKey: key) else {
                reading.values[key] = declared[key]
                continue
            }
            let value: PartFace.Value?
            if let number = saved as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { value = .bool(number.boolValue) }
                else { value = .double(number.doubleValue) }
            } else if let text = saved as? String { value = .string(text) }
            else { value = nil }
            let expected = declared[key]
            let valid: Bool
            switch (expected, value) {
            case (.some(.bool), .some(.bool)), (.some(.string), .some(.string)), (.some(.double), .some(.double)), (nil, .some): valid = true
            default: valid = false
            }
            if valid, let value {
                if key == SimpleViewMode.key, case .string(let mode) = value, !SimpleViewMode.choices.contains(mode) {
                    reading.issues[key] = "The saved view is unavailable. Choose Simple, Advanced, Agent or HUD explicitly."
                    reading.values[key] = value
                } else if key == HazeColor.key, case .string(let color) = value,
                          !HazeColor.allCases.contains(where: { $0.rawValue == color }) {
                    reading.issues[key] = "The saved glass color is unsupported. Choose a glass color explicitly in Settings."
                } else if case .double(let number) = value, !number.isFinite {
                    reading.issues[key] = "The saved preference \(key) is not a finite number. Set it explicitly in Settings."
                } else {
                    reading.values[key] = value
                }
            } else {
                reading.issues[key] = "The saved preference \(key) has an unsupported value. Set it explicitly in Settings."
            }
        }
        return reading
    }

}
