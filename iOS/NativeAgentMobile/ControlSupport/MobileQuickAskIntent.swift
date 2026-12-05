import AppIntents
import Foundation
// Blueprint: | `MobileQuickAskIntent.swift` | Quick Ask shortcut and support for the phone control |

enum MobileAskDestination: String, AppEnum {
    case ask
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Destination"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.ask: "Quick Ask"]
}

/// Compiled into app and control extension so OpenIntent executes in the app; the group flag survives cold launch.
struct MobileQuickAskIntent: OpenIntent {
    static let title: LocalizedStringResource = "Quick Ask"
    @Parameter(title: "Destination", default: .ask) var target: MobileAskDestination
    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let defaults = MobileQuickAskRoute.defaults else {
            throw NSError(domain: "NativeAgentQuickAsk", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "NativeAgent's shared storage is unavailable."])
        }
        defaults.set(true, forKey: MobileQuickAskRoute.key)
        NotificationCenter.default.post(MobileQuickAskRoute.Requested())
        return .result()
    }
}

enum MobileQuickAskRoute {
    static let key = "NativeAgentMobile.quickAsk"
    struct Requested: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    static var defaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentAppGroupID") as? String else { return nil }
        return UserDefaults(suiteName: group)
    }
    static var isPending: Bool { defaults?.bool(forKey: key) == true }
    static func consume() -> Bool {
        guard isPending else { return false }
        defaults?.removeObject(forKey: key)
        return true
    }
}
