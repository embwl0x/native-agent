// Blueprint: | `NativeCognitionSleepOutcome.swift` | Report terminal substrate, body and journal save outcomes |

public struct NativeCognitionSleepOutcome: Sendable, Equatable {
    public let substrate: String
    public let body: String
    public let unlivedMoments: Int?

    public static let noMind = NativeCognitionSleepOutcome(substrate: "no mind: setup had not finished",
                                                           body: "no mind: setup had not finished", unlivedMoments: 0)

    public var summary: String {
        "substrate \(substrate); body \(body); unlived moments \(unlivedMoments.map(String.init) ?? "unknown")"
    }
}
