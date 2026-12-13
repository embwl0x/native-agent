import Foundation
// Blueprint: | `OrganWake.swift` | Wake inputs and their observed reason |

public enum OrganWake: Sendable, Equatable {
    case every(TimeInterval)
    case onChange

    public var period: TimeInterval? {
        if case .every(let period) = self { return max(0, period) }
        return nil
    }
}
