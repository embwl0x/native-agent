import Foundation
// Blueprint: | `NativeCognitionRuntimeChange.swift` | Describe a cognitive runtime change |

public struct NativeCognitionRuntimeChange: Sendable, Equatable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}
