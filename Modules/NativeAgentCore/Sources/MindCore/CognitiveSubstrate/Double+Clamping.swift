import Foundation
// Blueprint: | `Double+Clamping.swift` | `Double.clamped01`, `finiteClamped01` and `clampedSigned`: shared unit/signed clamps for substrate and organism magnitudes |

extension Double {
    func clamped01() -> Double { Swift.min(1, Swift.max(0, self)) }

    func finiteClamped01(fallback: Double = 0) -> Double { isFinite ? clamped01() : fallback }

    func clampedSigned() -> Double { Swift.min(1, Swift.max(-1, self)) }
}
