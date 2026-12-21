import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
import MacNerves
import DeskCore
import ProviderRouting
import MindCore
// Blueprint: | `SettingsActions+Personality.swift` | Profile-owned name and checked-Trust dream controls |

extension SettingsActions {
    static let personalityRows: [QuietSetting] = {
        var rows: [QuietSetting] = []
        rows.append(defaultsBool(
            id: "personality.self_improvement", page: "settings",
            label: "Overnight revision", key: "selfImprovementEnabled", defaultOn: true,
            note: "Overnight, I may try revising a part that keeps failing or takes several rounds to do the same work."
        ).ownedByMind())
        rows.append(QuietSetting(
            id: "personality.dreams", page: "settings", label: "Dreams at night",
            kind: .boolean,
            note: "On, I dream at night; it shows whether my dreams can actually run, not only what was asked.",
            read: .dreams,
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Dreams at night")
                guard await appModel.setDreamCycleEnabled(enabled) else {
                    throw QuietSettingError.unavailable(
                        appModel.dreamError ?? "The dream setting could not be saved.")
                }
            }
        ).ownedByMind())
        rows.append(QuietSetting(
            id: "personality.rem_cycle", page: "settings",
            label: "Weekly dream consolidation", kind: .boolean,
            read: .remCycle,
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Weekly dream consolidation")
                guard await appModel.setRemCycleEnabled(enabled) else {
                    throw QuietSettingError.unavailable(
                        appModel.dreamError ?? "The weekly consolidation setting could not be saved.")
                }
            }
        ).ownedByMind())
        rows.append(QuietSetting(
            id: "personality.rem_approval_mode", page: "personality",
            label: "REM approval", kind: .text,
            note: "Always manual, and not a setting: every REM proposal is staged for approval "
                + "before it changes a memory. There is no automatic mode to switch to. Shown "
                + "here so the agent can say why a REM run produced proposals and not changes.",
            read: { _ in .string("manual") }
        ))
        rows.append(QuietSetting(
            id: "personality.studio_shelf_slots", page: "personality",
            label: "Studio shelf slots in use", kind: .number,
            note: "The shelf holds at most \(StudioWorkingShelf.capacity) slots and that cap is fixed, not a setting. The "
                + "slots themselves are written as one complete ordered list by app studio.shelf_set, "
                + "not one at a time, so this is the count only.",
            read: { appModel in
                let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                let slots = try StudioWorkingShelf(dataRoot: root).selections()
                return .int(Int64(slots.count))
            }
        ))
        return rows
    }()

    static let personalityName = QuietSetting(
        id: "personality.name", page: "personality", label: "Name",
        kind: .text,
        note: "The name the app shows and the agent goes by. A generic label is refused.",
        read: { appModel in .string(try loadedPersonality(appModel).name) },
        write: { appModel, value, context in
            _ = try loadedPersonality(appModel)
            let name = try stringValue(value, "Name")
            if let problem = await appModel.savePersonalityName(name) {
                throw QuietSettingError.unavailable("The name was not saved: \(problem)")
            }
        }
    )

    static let personalityUserName = QuietSetting(
        id: "personality.user_name", page: "personality", label: "Your name",
        kind: .text,
        note: "The name the agent should call the user. Use 1 to 80 characters without control characters.",
        read: { host in try loadedPersonality(host).userName.map(JSONValue.string) ?? .null },
        write: { host, value, context in
            let previous = try loadedPersonality(host).userName
            let name = try stringValue(value, "Your name")
            do { try await host.savePersonalityUserName(name) }
            catch PersonaWriteError.invalidInput(let message) { throw QuietSettingError.badValue(message) }
            if previous?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                context.detail.record("undo_unavailable", .string("There was no previous name to restore."))
            } else if let previous, (try? PersonaEngine.checkedUserName(previous)) == nil {
                context.detail.record("undo_unavailable", .string("The previous name does not meet the current name requirements."))
            }
        }
    ).ownedByMind()

    @MainActor
    private static func loadedPersonality(_ host: any SettingsHost) throws -> PersonalityProfile {
        if let problem = host.personalityError {
            throw QuietSettingError.unavailable("""
                Personality is unavailable: \(problem). Open Personality and repair its reported profile error before reading or changing the name.
                """)
        }
        guard let profile = host.personality else {
            throw QuietSettingError.unavailable("""
                Personality is unavailable. Open Personality and repair its reported profile error before reading or changing the name.
                """)
        }
        return profile
    }
}
