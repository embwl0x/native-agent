// Blueprint: | `OperationDeadlines.swift` | Hold enclosing deadlines and pause them for user waits |

public struct OperationDeadlines: Sendable {
    var values: [TurnDeadline] = []
    public var onHumanWait: (@Sendable (Bool) -> Void)?
    public init(onHumanWait: (@Sendable (Bool) -> Void)? = nil) { self.onHumanWait = onHumanWait }
    package var hasWallClockLimit: Bool { values.contains { $0.clock == .wallClock } }

    /// Life renews every ceiling held here and every call watch in the same call's tree, so work holding an older copy of this chain
    /// (a body admitted after it was made, a deferred ability) still reaches the calls it runs inside.
    public func progressed() { for deadline in reach { deadline.renew() } }
    public var innermostCall: TurnDeadline? { values.last(where: { $0.isCall }) }
    /// Human waits pause active-work clocks, never wall clocks; the same held ceilings resume on exit. The user's wait is not silence.
    public nonisolated(nonsending) func withHumanWait<T>(_ work: () async throws -> T) async rethrows -> T {
        let paused = reach.map { ($0, $0.pause()) }
        onHumanWait?(true)
        defer { onHumanWait?(false); for (deadline, token) in paused { deadline.resume(token) } }
        return try await work()
    }
    private var reach: [TurnDeadline] {
        var seen = Set<ObjectIdentifier>()
        return (values + (innermostCall?.tree() ?? [])).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }
}
