import Foundation
// Blueprint: | `OperationWaitBudget.swift` | Wait ceiling while the producer retains settlement |

public struct OperationWaitBudget: Sendable {
    public let deadline: ContinuousClock.Instant?

    public init(deadline: ContinuousClock.Instant? = nil) { self.deadline = deadline }

    public func capped(seconds: Double) -> Self {
        let ceiling = ContinuousClock.now.advanced(by: .seconds(seconds))
        return Self(deadline: deadline.map { min($0, ceiling) } ?? ceiling)
    }

    public struct Exceeded: Error, LocalizedError, Sendable {
        public var errorDescription: String? { "The tool call exceeded its deadline." }
        public init() {}
    }

    public var expired: Bool { deadline.map { ContinuousClock.now >= $0 } ?? false }

    public var wallDate: Date? {
        guard let deadline else { return nil }
        let left = ContinuousClock.now.duration(to: deadline).components
        return Date().addingTimeInterval(Double(left.seconds) + Double(left.attoseconds) * 1e-18)
    }

    public var cancellationError: any Error {
        expired ? Exceeded() : CancellationError()
    }

    func arm(_ cancel: @escaping @Sendable () -> Void) -> Task<Void, Never>? {
        guard let deadline else { return nil }
        return Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            guard !Task.isCancelled else { return }
            cancel()
        }
    }

    public static func withDeadline<T: Sendable>(
        seconds: Double,
        budget: OperationWaitBudget = .init(),
        _ work: @escaping @Sendable (OperationWaitBudget) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let budget = budget.capped(seconds: seconds)
        guard !budget.expired else { throw Exceeded() }
        let result = ContinuationOnce<Result<T, Error>>()
        let body = Task {
            do {
                try Task.checkCancellation()
                let value = try await work(budget)
                if budget.expired { throw Exceeded() }
                result.resume(.success(value))
            } catch { result.resume(.failure(budget.expired ? Exceeded() : error)) }
        }
        return try await result.wait(budget: budget, cancellingWith: .failure(budget.cancellationError),
            onCancel: { body.cancel() }).get()
    }
}
