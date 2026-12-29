import Foundation
import NativeAgentShared
// Blueprint: | `TelegramChatSendLane.swift` | One send at a time per chat, cancellable while queued, respecting Telegram's retry interval without resending |

actor TelegramChatSendLane {
    static let shared = TelegramChatSendLane()

    private struct Waiter {
        let id: UUID
        let done: ScopedWaiter
    }

    private var busy: Set<Int> = []
    private var waiting: [Int: [Waiter]] = [:]
    private var cooldownUntil: [Int: Date] = [:]

    func run<T: Sendable>(
        chatId: Int,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire(chatId)
        defer { release(chatId) }
        try Task.checkCancellation()
        if let wait = try cooldownNanoseconds(chatId) {
            try await Task.sleep(nanoseconds: wait)
        }
        do {
            return try await operation()
        } catch let error as TelegramAPIFailure {
            if let seconds = error.retryAfter { try noteRetryAfter(chatId, seconds: seconds) }
            throw error
        }
    }

    private func acquire(_ chatId: Int) async throws {
        guard busy.contains(chatId) else {
            busy.insert(chatId)
            return
        }
        let waiterId = UUID()
        let done = ScopedWaiter()
        waiting[chatId, default: []].append(Waiter(id: waiterId, done: done))
        await done.park()
        if let index = waiting[chatId]?.firstIndex(where: { $0.id == waiterId }) {
            waiting[chatId]?.remove(at: index)
            if waiting[chatId]?.isEmpty == true { waiting[chatId] = nil }
            throw CancellationError()
        }
    }

    private func release(_ chatId: Int) {
        guard var queue = waiting[chatId], !queue.isEmpty else {
            waiting[chatId] = nil
            busy.remove(chatId)
            return
        }
        let next = queue.removeFirst()
        waiting[chatId] = queue.isEmpty ? nil : queue
        next.done.resume()
    }

    private func cooldownNanoseconds(_ chatId: Int) throws -> UInt64? {
        guard let until = cooldownUntil[chatId] else { return nil }
        let remaining = until.timeIntervalSinceNow
        guard remaining > 0 else {
            cooldownUntil[chatId] = nil
            return nil
        }
        return try _tgDurationNanoseconds(remaining)
    }

    private func noteRetryAfter(_ chatId: Int, seconds: TimeInterval) throws {
        _ = try _tgDurationNanoseconds(seconds)
        let until = Date().addingTimeInterval(seconds)
        guard cooldownUntil[chatId].map({ $0 < until }) ?? true else { return }
        cooldownUntil[chatId] = until
    }
}

func _tgSendInChatLane<T: Sendable>(
    chatId: Int? = nil,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    guard let chatId else { return try await operation() }
    return try await TelegramChatSendLane.shared.run(chatId: chatId, operation: operation)
}

private func _tgDurationNanoseconds(_ seconds: TimeInterval) throws -> UInt64 {
    guard seconds.isFinite, seconds >= 0,
          let value = UInt64(exactly: (seconds * 1_000_000_000).rounded(.up)) else {
        throw TelegramAPIFailure(kind: .invalidDuration, operation: "retry_after",
                                 telegramDescription: "Server retry duration cannot be represented by the transport timer")
    }
    return value
}
