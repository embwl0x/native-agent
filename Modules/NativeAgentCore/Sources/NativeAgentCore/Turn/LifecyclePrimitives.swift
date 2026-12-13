import Foundation
import NativeAgentShared
import os

// Blueprint: | `LifecyclePrimitives.swift` | `ScopedWaiter`, `BoundedWait`: parking and bounded waits |


public typealias ScopedWaiter = NativeAgentShared.ScopedWaiter


public struct BoundedWaitTimeout: Error, LocalizedError, Sendable, Equatable {
    public let reason: String
    public let seconds: TimeInterval

    public init(reason: String, seconds: TimeInterval) {
        self.reason = reason
        self.seconds = seconds
    }

    public var errorDescription: String? {
        "Timed out after \(seconds.rounded())s waiting for \(reason)."
    }
}

public enum BoundedWait {
    public static let logger = Logger(subsystem: "com.nativeagent.core", category: "bounded-wait")

    public static let maxDeadlineSeconds: TimeInterval = 900

    public static func run<T: Sendable>(
        seconds: TimeInterval,
        reason: String,
        deadlines: OperationDeadlines,
        operation: @escaping @Sendable (OperationDeadlines) async throws -> T
    ) async throws -> T {
        guard seconds > 0, seconds.isFinite else {
            throw BoundedWaitTimeout(reason: reason, seconds: max(0, seconds))
        }
        let deadline = clampedDeadline(seconds, reason: reason)
        do {
            let value = try await TurnDeadline.withThrowingDeadline(seconds: deadline, clock: .wallClock, deadlines: deadlines, operation)
            try Task.checkCancellation()
            return value
        } catch is TurnDeadline.DeadlineExceeded {
            try Task.checkCancellation()
            logger.error(
                "bounded wait expired after \(deadline, privacy: .public)s: \(reason, privacy: .public)"
            )
            throw BoundedWaitTimeout(reason: reason, seconds: deadline)
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    static func clampedDeadline(_ seconds: TimeInterval, reason: String) -> TimeInterval {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        guard seconds > maxDeadlineSeconds else { return seconds }
        logger.error(
            """
            bounded wait deadline \(seconds, privacy: .public)s exceeds the \
            \(maxDeadlineSeconds, privacy: .public)s maximum; clamped: \(reason, privacy: .public)
            """
        )
        return maxDeadlineSeconds
    }
}
