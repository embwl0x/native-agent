import Foundation
// Blueprint: | `MacNativeActionFailure.swift` | Typed native Accessibility action failure and refusal |

package enum MacNativeActionFailure: Error, LocalizedError {
    case driver(String), selfTarget, renderer(String), evidence(String), appPermission(MacAppActRefusal)
    package var errorDescription: String? {
        switch self {
        case .driver(let detail): detail
        case .selfTarget: "NativeAgent does not act on its own app through Accessibility."
        case .renderer(let detail): detail
        case .evidence(let detail): detail
        case .appPermission(let refusal): refusal.message
        }
    }
}
