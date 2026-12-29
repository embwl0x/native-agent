import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextQueryEmbeddingTicket.swift` | Turn query embedding request, waiter and publication ticket |

public final class ContextQueryEmbeddingTicket: Sendable {
    private let result = Mutex<Result<ContextQueryEmbeddingValue, NativeSemanticQueryError>?>(nil)
    private let ready = ScopedWaiter()

    public init() {}

    public convenience init(unavailable cause: String) {
        self.init()
        fail(cause)
    }

    public func checkedValue() async throws -> ContextQueryEmbeddingValue {
        try Task.checkCancellation()
        if let settled = result.withLock({ $0 }) { return try settled.get() }
        await ready.park()
        try Task.checkCancellation()
        return try result.withLock { result in
            result ?? .failure(NativeSemanticQueryError(detail: "The semantic wait ended without complete readings."))
        }.get()
    }

    public var unavailable: String? {
        result.withLock { result in
            if case .failure(let error) = result { return error.detail }
            return nil
        }
    }

    public func fail(_ cause: String) {
        let settled = result.withLock { result in
            guard result == nil else { return false }
            result = .failure(NativeSemanticQueryError(detail: cause))
            return true
        }
        if settled { ready.resume() }
    }

    public func publish(_ value: ContextQueryEmbeddingValue) {
        guard value.isUsable else { fail("The semantic reader returned malformed readings."); return }
        let settled = result.withLock { result in
            guard result == nil else { return false }
            result = .success(value)
            return true
        }
        if settled { ready.resume() }
    }
}

public struct NativeSemanticQueryError: Error, LocalizedError, Sendable {
    public let detail: String
    public init(detail: String) {
        self.detail = detail
    }
    public var errorDescription: String? { "Context semantic read unavailable: " + detail }
}

public struct ContextQueryEmbeddingValue: Sendable, Equatable {
    public let readings: ContextQueryReadings
    public let participants: [String]
    public let modelFingerprint: String
    public let modelID: String

    public init(readings: ContextQueryReadings, participants: [String] = [], modelFingerprint: String, modelID: String) {
        self.readings = readings
        self.participants = participants
        self.modelFingerprint = modelFingerprint
        self.modelID = modelID
    }

    package var passages: [Data: [Float]] = [:]

    package var ask: [Float]? { readings.message.first }

    public var isUsable: Bool {
        !modelFingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && readings.areUsable
    }
}
