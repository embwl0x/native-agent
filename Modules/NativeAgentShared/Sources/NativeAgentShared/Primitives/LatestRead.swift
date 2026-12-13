// Blueprint: | `LatestRead.swift` | `LatestRead`: owner-isolated reads return their result; publication advances only |

public final class LatestRead {
    public final class Ticket: Sendable {
        fileprivate init() {}
    }
    private var pending: [Ticket] = []

    public func begin() -> Ticket {
        let ticket = Ticket()
        pending.append(ticket)
        return ticket
    }

    public func retire(_ ticket: Ticket) {
        pending.removeAll { $0 === ticket }
    }

    public func canPublish(_ ticket: Ticket) -> Bool {
        !Task.isCancelled && pending.contains { $0 === ticket }
    }

    private func advance(_ ticket: Ticket, if commit: () -> Bool) {
        guard canPublish(ticket), commit(),
              let position = pending.firstIndex(where: { $0 === ticket }) else { return }
        pending.removeSubrange(...position)
    }

    public func publish(_ ticket: Ticket, _ commit: () -> Void) {
        advance(ticket, if: {
            commit()
            return true
        })
    }

    public nonisolated init() {}

    public func read<Value>(
        isolation: isolated (any Actor)? = #isolation,
        _ load: () async throws -> Value,
        publish: (Value) -> Void
    ) async rethrows -> Value {
        try await readPublishing(isolation: isolation, load, publishIf: { value in
            publish(value)
            return true
        })
    }

    public func readPublishing<Value>(
        isolation: isolated (any Actor)? = #isolation,
        _ load: () async throws -> Value,
        publishIf: (Value) -> Bool
    ) async rethrows -> Value {
        let ticket = begin()
        defer { retire(ticket) }
        let value = try await load()
        advance(ticket, if: { publishIf(value) })
        return value
    }

    public func write(_ publish: () -> Void) {
        pending.removeAll()
        publish()
    }
}
