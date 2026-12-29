import SwiftUI
import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `NativeAgentDesign.swift` | `NativeAgentAppearance`: the phone's color-scheme control |

enum NativeAgentAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "NativeAgentMobile.appearance"

    @MainActor static var settingControl: PhoneLocalSetting {
        PhoneLocalSetting(id: "phone.appearance", label: "\(PhoneDevice.name) color scheme", type: "choice",
            choices: allCases.map(\.rawValue), read: {
                let raw = PhoneLook.shared.scheme
                guard Self(rawValue: raw) != nil else {
                    throw PhoneLocalSetting.failure("The saved \(PhoneDevice.name) appearance is invalid. Choose a color scheme in \(PhoneDevice.name) NativeAgent Settings.")
                }
                return raw
            }, write: { raw, authority in
                guard Self(rawValue: raw) != nil else { throw PhoneLocalSetting.failure("Choose a listed color scheme.") }
                try authority.checkMutation(Self.settingControl.read())
                PhoneLook.shared.save(scheme: raw)
            })
    }

    case system
    case light
    case dark

    var id: String { rawValue }

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    static func resolved(_ rawValue: String) -> NativeAgentAppearance {
        NativeAgentAppearance(rawValue: rawValue) ?? .system
    }
}
