import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TelegramUpdateClaim.swift` | Durable Telegram claim state, reply evidence and exact wire decoding. |

enum TelegramUpdateClaimPhase: String, Sendable, Equatable, Codable {
    case pending
    case awaitingSpeechPermission = "awaiting_speech_permission"
    case processing
    case completed
    case outcomeUnknown = "outcome_unknown"
    case sentUnconfirmed = "sent_unconfirmed"
    case failedBeforeAnswer = "failed_before_answer"
    case quarantined
    case stopped
}

struct TelegramUpdateClaim: Sendable, Codable, Equatable {
    var lifeID: String? = nil
    let updateId: Int
    var update: TelegramUpdate
    var begun: Bool? = nil
    var phase: TelegramUpdateClaimPhase
    var assistantDelivery: TelegramAssistantDeliveryState? = nil
    var assistantRunId: String? = nil
    var assistantSessionId: String? = nil
    var assistantOriginRunId: String? = nil
    var settledAssistantRuns: [String: String] = [:]
    var noRecoverableAnswer = false
    var failedBeforeAnswer = false

    var quarantineReason: String? = nil
    var resolvedRetryText: String?
    var resolvedRetryMessage: TelegramMessage?
    var resolvedRetrySourceSessionId: String? = nil
    var resolvedSessionId: String?
    let claimedAt: String
    var updatedAt: String

    var isOpen: Bool { begun != true && [.pending, .processing, .awaitingSpeechPermission].contains(phase) }

    func replyVerdict(run: String) -> String? {
        guard quarantineReason == nil, phase != .quarantined, phase != .stopped else { return nil }
        if let verdict = settledAssistantRuns[run] {
            return ["completed", "sent_unconfirmed", "failed_before_answer"].contains(verdict) ? verdict : nil
        }
        guard assistantRunId == run, let delivery = assistantDelivery else { return nil }
        switch delivery.status {
        case .delivered: return failedBeforeAnswer ? "failed_before_answer" : "completed"
        case .unconfirmed: return phase == .sentUnconfirmed ? "sent_unconfirmed" : nil
        case .pending, .preview, .uncertainPreview: return nil
        }
    }

    var isSettled: Bool {
        guard phase == .completed || phase == .failedBeforeAnswer else { return false }
        return noRecoverableAnswer
            || ((phase == .failedBeforeAnswer || assistantDelivery?.isDelivered != false)
                && (assistantRunId == nil || assistantDelivery != nil))
    }
}

extension TelegramUpdateClaim {
    enum CodingKeys: String, CodingKey {
        case schemaVersion, lifeID, updateId, update, begun, phase, assistantDelivery, assistantRunId, assistantSessionId,
            assistantOriginRunId, settledAssistantRuns, noRecoverableAnswer, failedBeforeAnswer, quarantineReason,
            resolvedRetryText, resolvedRetryMessage, resolvedRetrySourceSessionId, resolvedSessionId, claimedAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(JSONValue.self, forKey: .schemaVersion) == .int(1),
              case .int(let rawId) = try values.decode(JSONValue.self, forKey: .updateId),
              let id = Int(exactly: rawId) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid claim schema or ID"))
        }
        updateId = id
        update = try values.decode(TelegramUpdate.self, forKey: .update)
        begun = try values.decodeIfPresent(Bool.self, forKey: .begun)
        phase = try values.decode(TelegramUpdateClaimPhase.self, forKey: .phase)
        claimedAt = try values.decode(String.self, forKey: .claimedAt)
        updatedAt = try values.decode(String.self, forKey: .updatedAt)
        let string: (CodingKeys) throws -> String? = { key in
            guard let raw = try values.decodeIfPresent(String.self, forKey: key) else { return nil }
            guard key == .resolvedRetryText || !raw.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Empty claim metadata")
            }
            return raw
        }
        lifeID = try string(.lifeID)
        assistantRunId = try string(.assistantRunId)
        assistantSessionId = try string(.assistantSessionId)
        assistantOriginRunId = try string(.assistantOriginRunId)
        quarantineReason = try string(.quarantineReason)
        resolvedRetryText = try string(.resolvedRetryText)
        resolvedSessionId = try string(.resolvedSessionId)
        resolvedRetryMessage = try values.decodeIfPresent(TelegramMessage.self, forKey: .resolvedRetryMessage)
        resolvedRetrySourceSessionId = try string(.resolvedRetrySourceSessionId)
        assistantDelivery = try values.decodeIfPresent(TelegramAssistantDeliveryState.self, forKey: .assistantDelivery)
        settledAssistantRuns = try values.decode([String: String].self, forKey: .settledAssistantRuns)
        noRecoverableAnswer = try values.decode(Bool.self, forKey: .noRecoverableAnswer)
        failedBeforeAnswer = try values.decode(Bool.self, forKey: .failedBeforeAnswer)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(1, forKey: .schemaVersion)
        try values.encode(lifeID, forKey: .lifeID)
        try values.encode(updateId, forKey: .updateId)
        try values.encode(update, forKey: .update)
        try values.encodeIfPresent(begun, forKey: .begun)
        try values.encode(phase, forKey: .phase)
        try values.encode(assistantDelivery, forKey: .assistantDelivery)
        try values.encode(assistantRunId, forKey: .assistantRunId)
        try values.encode(assistantSessionId, forKey: .assistantSessionId)
        try values.encode(assistantOriginRunId, forKey: .assistantOriginRunId)
        try values.encode(settledAssistantRuns, forKey: .settledAssistantRuns)
        try values.encode(noRecoverableAnswer, forKey: .noRecoverableAnswer)
        try values.encode(failedBeforeAnswer, forKey: .failedBeforeAnswer)
        try values.encode(quarantineReason, forKey: .quarantineReason)
        try values.encode(resolvedRetryText, forKey: .resolvedRetryText)
        try values.encode(resolvedRetryMessage, forKey: .resolvedRetryMessage)
        try values.encodeIfPresent(resolvedRetrySourceSessionId, forKey: .resolvedRetrySourceSessionId)
        try values.encode(resolvedSessionId, forKey: .resolvedSessionId)
        try values.encode(claimedAt, forKey: .claimedAt)
        try values.encode(updatedAt, forKey: .updatedAt)
    }
}
