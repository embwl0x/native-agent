import CoreFoundation
import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OwnWork.swift` | The user's choice of how much the agent starts on its own, its saved level, who can raise it and how a pursuit rests |

public enum OwnWork: String, CaseIterable, Sendable {
    case off, once, few, whenever

    static let id = "settings.own_work"
    static let label = "What I start on my own"
    struct Changed: BodySignal {}

    public static let key: String = {
        let defaults = UserDefaults.standard, key = "ownWork", old = "studioWanderEnabled"
        if let saved = defaults.object(forKey: old) {
            if defaults.object(forKey: key) == nil {
                if let flag = saved as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                    defaults.set((flag.boolValue ? OwnWork.whenever : OwnWork.off).rawValue, forKey: key)
                } else {
                    defaults.set(saved, forKey: key)
                }
            }
            defaults.removeObject(forKey: old)
        }
        return key
    }()

    static func saved(_ defaults: UserDefaults = .standard) -> Self? {
        guard let value = defaults.object(forKey: key) else { return .whenever }
        return (value as? String).flatMap(Self.init(rawValue:))
    }

    static var current: Self {
        guard NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) else { return .off }
        return saved() ?? .off
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .once: "Once a day"
        case .few: "A few times a day"
        case .whenever: "Whenever I like"
        }
    }

    var detail: String {
        switch self {
        case .off: "I leave my own work on the Desk. I still do what you ask."
        case .once: "While you're away I can take one thought or one round of my own work each day."
        case .few: "While you're away I can take up to three thoughts or rounds of my own work each day."
        case .whenever: "While you're away I choose when to start and can keep going from round to round."
        }
    }

    var hours: Int {
        switch self {
        case .off: 0
        case .once: 1
        case .few: 3
        case .whenever: .max
        }
    }

    static func filingRefusal(_ step: DeskStep) -> JSONValue? {
        guard step.ownWork == true, current == .off else { return nil }
        return AppToolExecutor.doorRefusal("own_work_off", "My own work is off. I added nothing.",
            remedy: "none", "See Settings › My inner life › " + label + ".")
    }

    static func rest(_ item: DeskItem) -> String? {
        guard item.isOwnWork, !item.status.isTerminal, !item.isStopped, !item.waitsOnParty else { return nil }
        guard NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) else { return "Resting while my inner life is off" }
        switch saved() {
        case .off: return "Resting · my own work is off"
        case .once: return "Resting · once a day"
        case .few: return "Resting · up to three times a day"
        case .whenever: return nil
        case nil: return "Resting until you fix What I start on my own in Settings"
        }
    }

    static var setting: QuietSetting {
        QuietSetting(id: id, page: "settings", label: label, kind: .choice, choices: allCases.map(\.rawValue),
            note: "Few means three.",
            read: { _ in
                guard let level = saved() else {
                    throw QuietSettingError.unreadable("I can't read this level. Pick one to repair it.")
                }
                return .string(level.rawValue)
            },
            write: { _, value, _ in
                guard let raw = value.stringValue, let level = Self(rawValue: raw) else {
                    throw QuietSettingError.badValue("Pick a level for \(label).")
                }
                guard saved() != level else { return }
                UserDefaults.standard.set(level.rawValue, forKey: key)
                NotificationCenter.default.post(Changed())
            }
        ).watchingDefaults(key).userRaises()
    }
}
