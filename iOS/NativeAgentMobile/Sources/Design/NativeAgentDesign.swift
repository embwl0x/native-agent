import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `NativeAgentDesign.swift` | `NativeAgentAppearance`: the phone's color-scheme control |

enum NativeAgentAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "NativeAgentMobile.appearance"

    @MainActor static var settingControl: PhoneLocalSetting {
        PhoneLocalSetting(id: "phone.appearance", label: "iPhone color scheme", type: "choice",
            choices: allCases.map(\.rawValue), read: {
                guard let saved = UserDefaults.standard.object(forKey: storageKey) else { return system.rawValue }
                guard let raw = saved as? String, Self(rawValue: raw) != nil else {
                    throw PhoneLocalSetting.failure("The saved iPhone appearance is invalid. Choose a color scheme in iPhone NativeAgent Settings.")
                }
                return raw
            }, write: { raw, authority in
                guard Self(rawValue: raw) != nil else { throw PhoneLocalSetting.failure("Choose a listed color scheme.") }
                try authority.checkMutation(Self.settingControl.read())
                UserDefaults.standard.set(raw, forKey: storageKey)
            })
    }

    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    static func resolved(_ rawValue: String) -> NativeAgentAppearance {
        NativeAgentAppearance(rawValue: rawValue) ?? .system
    }
}
