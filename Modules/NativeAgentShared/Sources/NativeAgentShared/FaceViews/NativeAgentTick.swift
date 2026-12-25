#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Blueprint: | `NativeAgentTick.swift` | `NativeAgentTick`: what the hand feels: on the phone for a change, named by the table in `NativeAgentMotion`: a light tick for an act given, a firm one when the Mac says it is done, a distinct one when it is refused and a soft one for a finished reply; silent while the phone hears the user (`isHushed`, set by the app), and on both an `edge` where a drag crosses something real, the only one the Mac's trackpad gives |

public enum NativeAgentTick: Sendable {
    case light, firm, refused, soft, edge

    @MainActor public static var isHushed: @MainActor () -> Bool = { false }

    @MainActor public func play() {
        #if os(iOS)
        guard !Self.isHushed() else { return }
        switch self {
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .firm: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .soft: UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .refused: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .edge: UISelectionFeedbackGenerator().selectionChanged()
        }
        #else
        if self == .edge { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        #endif
    }
}
