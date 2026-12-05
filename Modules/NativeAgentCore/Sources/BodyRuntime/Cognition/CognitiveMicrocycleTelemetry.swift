import Foundation
// Blueprint: | `CognitiveMicrocycleTelemetry.swift` | Record microcycle timing and outcome counts |

public struct CognitiveMicrocycleTelemetry: Sendable, Equatable {
    public let runtimeInstanceId: String
    public let processIdentifier: Int32
    public let runtimeInitializedAt: Date
    public var scheduledSignalCount: UInt64 = 0
    public var coalescedReplacementCount: UInt64 = 0
    public var executedCount: UInt64 = 0
    public var completedCount: UInt64 = 0
    public var skippedCount: UInt64 = 0
    public var failedCount: UInt64 = 0
    public var lastScheduledAt: Date?
    public var lastStartedAt: Date?
    public var lastFinishedAt: Date?
    public var lastReason: String?
    public var lastOutcome: String?
    public var lastDurationMilliseconds: Int?

    public static func fresh(now: Date = Date()) -> Self {
        Self(
            runtimeInstanceId: UUID().uuidString.lowercased(),
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            runtimeInitializedAt: now
        )
    }
}
