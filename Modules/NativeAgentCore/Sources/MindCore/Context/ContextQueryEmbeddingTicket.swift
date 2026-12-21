import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextQueryEmbeddingTicket.swift` | Turn query embedding request, waiter and publication ticket |

public final class ContextQueryEmbeddingTicket: Sendable {
    private let result = Mutex<Result<ContextQueryEmbeddingValue, NativeSemanticQueryError>?>(nil)
    private let ready = ScopedWaiter()

    public init() {}

    public convenience init(unavailable cause: String, repairRequired: Bool = true) {
        self.init()
        fail(cause, repairRequired: repairRequired)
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

    public func fail(_ cause: String, repairRequired: Bool = true) {
        let settled = result.withLock { result in
            guard result == nil else { return false }
            result = .failure(NativeSemanticQueryError(detail: cause, repairRequired: repairRequired))
            return true
        }
        if settled { ready.resume() }
    }

    public func publish(
        _ embedding: [Float],
        alternate: [Float]? = nil,
        ownWords: [[Float]] = [],
        participants: [String] = [],
        modelFingerprint: String,
        modelID: String
    ) {
        let value = ContextQueryEmbeddingValue(values: embedding, alternateValues: alternate,
            ownWordsValues: ownWords, participants: participants, modelFingerprint: modelFingerprint, modelID: modelID)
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
    public let repairRequired: Bool
    public init(detail: String, repairRequired: Bool = true) {
        self.detail = detail
        self.repairRequired = repairRequired
    }
    public var errorDescription: String? { "Context semantic read unavailable: " + detail }
}

public struct ContextQueryEmbeddingValue: Sendable, Equatable {
    public let values: [Float]
    public fileprivate(set) var alternateValues: [Float]?
    public fileprivate(set) var ownWordsValues: [[Float]]
    public let participants: [String]
    public let modelFingerprint: String
    public let modelID: String

    public init(
        values: [Float],
        alternateValues: [Float]? = nil,
        ownWordsValues: [[Float]] = [],
        participants: [String] = [],
        modelFingerprint: String,
        modelID: String
    ) {
        self.values = values
        self.alternateValues = alternateValues
        self.ownWordsValues = ownWordsValues
        self.participants = participants
        self.modelFingerprint = modelFingerprint
        self.modelID = modelID
    }

    public var isUsable: Bool {
        !modelFingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !values.isEmpty
            && ([values] + (alternateValues.map { [$0] } ?? []) + ownWordsValues)
                .allSatisfy { $0.count == values.count && $0.allSatisfy(\.isFinite) }
    }
}
