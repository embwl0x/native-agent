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
        modelFingerprint: String,
        modelID: String
    ) {
        let value = ContextQueryEmbeddingValue(values: embedding, alternateValues: alternate,
            ownWordsValues: ownWords, modelFingerprint: modelFingerprint, modelID: modelID)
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
    /// A pending read or cold model is not evidence of a fault. The reader classifies its own cause.
    public let repairRequired: Bool
    public init(detail: String, repairRequired: Bool = true) {
        self.detail = detail
        self.repairRequired = repairRequired
    }
    public var errorDescription: String? { "Context semantic read unavailable: " + detail }
}

public struct ContextQueryEmbeddingValue: Sendable, Equatable {
    public let values: [Float]
    /// Embed both voices together and keep the better cosine; matching voices or unknown names supply no alternate reading.
    public fileprivate(set) var alternateValues: [Float]?
    /// Score a follow-up's own words and their other voice separately from its contextual query so prior exchanges cannot dilute a self-contained subject.
    /// Empty when the query is the message itself.
    public fileprivate(set) var ownWordsValues: [[Float]]
    public let modelFingerprint: String
    /// Read model ID and fingerprint from one runtime snapshot so selection uses the matching semantic floor.
    public let modelID: String

    public init(
        values: [Float],
        alternateValues: [Float]? = nil,
        ownWordsValues: [[Float]] = [],
        modelFingerprint: String,
        modelID: String
    ) {
        self.values = values
        self.alternateValues = alternateValues
        self.ownWordsValues = ownWordsValues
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
