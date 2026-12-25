import Foundation
import NativeAgentCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ChatStreamAccumulator.swift` | Coalesce stream deltas and publish final output, publishing retained prose before action and every word before a shown thing |

public actor ChatStreamAccumulator {
    public init() {}
    public static let publishInterval: TimeInterval = 0.07
    private var accumulated = ""
    private var accumulatedUTF16 = 0
    private var takenUTF16 = 0
    private var ticker: Task<Void, Error>?
    private var nextPublicationAt: ContinuousClock.Instant?

    public func consume(
        _ stream: AsyncThrowingStream<TurnStreamEvent, Error>,
        interval: TimeInterval,
        activityIdentity: MacChatTurnIdentity,
        onTurnActivity: @escaping @Sendable (MacChatTurnActivity) async -> Void,
        onMovement: @escaping @Sendable (MacChatTurnLifecycleInput.Kind) async -> Void,
        onShown: @escaping @MainActor @Sendable ([MultimodalAttachment]) throws -> Void,
        publish: @escaping @MainActor @Sendable (String, Int, Bool?, String?) throws -> Void
    ) async throws -> String {
        defer { ticker = nil; nextPublicationAt = nil }
        let shown = ShownToolNames()
        do {
            for try await update in stream {
                try Task.checkCancellation()
                var settled: Bool?, kept: String?, things: [MultimodalAttachment]?
                if case .replyTextSettled(let value) = update { settled = value }
                if case .shown(let value) = update { things = value }
                if case .proseKept(let value) = update { kept = value }
                if settled != nil || things != nil || kept != nil {
                    try await endTicker()
                    takenUTF16 = accumulatedUTF16
                    try await publish(accumulated, accumulatedUTF16, settled, kept)
                    if let things { try await onShown(things) }
                    continue
                }
                let delta: String
                switch update {
                case .delta(let text): delta = text
                case .toolUse, .toolResult, .unstartedStep, .notice:
                    if let activity = MacChatTurnActivityBoundary.activity(
                        from: update, identity: activityIdentity, shown: shown, at: Date()
                    ) { await onTurnActivity(activity) }
                    continue
                case .writing(let writing):
                    await onMovement(.moved(writing))
                    continue
                case .thinking:
                    try await endTicker()
                    if let snapshot = takeIfChanged() { try await publish(snapshot, takenUTF16, nil, nil) }
                    await onMovement(.thinking)
                    continue
                case .error(let message):
                    throw NSError(domain: "NativeAgentStream", code: -1,
                        userInfo: [NSLocalizedDescriptionKey: message])
                case .final, .replyTextSettled, .proseKept, .shown: continue
                }
                accumulated += delta
                accumulatedUTF16 += delta.utf16.count
                guard ticker == nil, accumulatedUTF16 > takenUTF16 else { continue }
                if let deadline = nextPublicationAt, deadline > .now {
                    armPublication(at: deadline, interval: interval, publish: publish)
                    continue
                }
                guard let snapshot = takeIfChanged() else { continue }
                try await publish(snapshot, takenUTF16, nil, nil)
                nextPublicationAt = .now + .seconds(interval)
                if accumulatedUTF16 > takenUTF16, let deadline = nextPublicationAt {
                    armPublication(at: deadline, interval: interval, publish: publish)
                }
            }
        } catch {
            ticker?.cancel()
            _ = await ticker?.result
            throw error
        }
        try await endTicker()
        try Task.checkCancellation()
        return accumulated
    }

    private func endTicker() async throws {
        ticker?.cancel()
        if case .failure(let error) = await ticker?.result, !(error is CancellationError) { throw error }
        ticker = nil
        nextPublicationAt = nil
    }

    private func armPublication(
        at deadline: ContinuousClock.Instant,
        interval: TimeInterval,
        publish: @escaping @MainActor @Sendable (String, Int, Bool?, String?) throws -> Void
    ) {
        ticker = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            try Task.checkCancellation()
            if let snapshot = self.takeIfChanged() {
                try await publish(snapshot, self.takenUTF16, nil, nil)
            }
            try Task.checkCancellation()
            self.nextPublicationAt = .now + .seconds(interval)
            self.ticker = nil
            if self.accumulatedUTF16 > self.takenUTF16, let next = self.nextPublicationAt {
                self.armPublication(at: next, interval: interval, publish: publish)
            }
        }
    }

    private func takeIfChanged() -> String? {
        guard accumulatedUTF16 > takenUTF16 else { return nil }
        takenUTF16 = accumulatedUTF16
        return accumulated
    }
}
