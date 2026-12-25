import SenseCore
import NativeAgentCore
import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `RuntimeReadProjection.swift` | Checked activity and the last observed input against the window of the model that ran |

public struct ActivityEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var title: String
    public var detail: String?
    public var status: String
    public var executionId: String?
    public var createdAt: String
}

public struct ActivityTailRecord: Decodable, Sendable {
    public let event: ActivityEvent
    public let subject: String?
    public let needsReconciliation: Bool

    private enum Field: String, CodingKey {
        case payload, occurrenceKey, jobId, itemHandle, itemId, handle, outcome
    }

    public init(from decoder: Decoder) throws {
        event = try ActivityEvent(from: decoder)
        let row = try decoder.container(keyedBy: Field.self)
        let fields = try? row.nestedContainer(keyedBy: Field.self, forKey: .payload)
        func text(_ key: Field) -> String? { try? fields?.decode(String.self, forKey: key) }
        if let occurrence = text(.occurrenceKey), !occurrence.isEmpty {
            subject = "occurrence:" + occurrence
        } else if let execution = event.executionId, !execution.isEmpty {
            subject = "execution:" + execution
        } else if let job = text(.jobId), !job.isEmpty {
            subject = "job:" + job
        } else {
            let key = [Field.itemHandle, .itemId, .handle].first { fields?.contains($0) == true }
            subject = key.flatMap(text).flatMap { $0.isEmpty ? nil : "item:" + $0 }
        }
        needsReconciliation = text(.outcome) == "unknown_after_restart"
    }
}

public struct ActivityTailReadout: Sendable {
    public let records: [ActivityTailRecord]
    public let malformedRowCount: Int
}

public enum RuntimeReadouts {
    public static func getSessionContext(
        sessionId: String,
        model: String? = nil,
        providerID: String,
        dataRoot: URL
    ) throws -> SessionContextStatus {
        let desk = WorkConversation.handle(sessionId) != nil
        guard let receipt = try LLMCallTraceRecorder.readSessionUsage(sessionId: sessionId,
            model: desk ? nil : model ?? "", providerID: providerID, dataRoot: dataRoot) else {
            throw RuntimeReadError.unreadableFeed("I have no measured request for this conversation on that route yet.")
        }
        guard let window = ContextBudgetPolicy.windowTokens(forModel: receipt.model, providerID: receipt.provider, dataRoot: dataRoot),
              window > 0 else {
            throw ProviderRoutingError.configurationFailed("I can't read the model's context window. Refresh its catalog in Providers.")
        }
        return SessionContextStatus(
            session_id: sessionId,
            used_tokens: receipt.lastRequestInputTokens,
            previous_turn_tokens: receipt.previousTurnInputTokens,
            turn_delta_tokens: receipt.turnInputDeltaTokens,
            budget: window,
            percent: Double(receipt.lastRequestInputTokens) / Double(window) * 100,
            model: receipt.model,
            context_loaded: true,
            context_mode: "provider_usage_receipt"
        )
    }

    @concurrent public static func getAutonomyKernel(dataRoot: URL) async throws -> AutonomyKernelSummary {
        let snapshot = try TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
        return TrustFacade.autonomyKernel(for: snapshot)
    }

    public static func getActivity(root: URL) async throws -> [ActivityEvent] {
        let readout = try await getActivityReadout(root: root)
        guard readout.malformedRowCount == 0 else {
            throw NSError(
                domain: "NativeAgentActivity",
                code: -422,
                userInfo: [NSLocalizedDescriptionKey: """
                    Activity history is unavailable (\(readout.malformedRowCount) damaged rows in the recent ledger). Repair the retained rows before \
                    relying on a complete history.
                    """]
            )
        }
        return readout.records.map(\.event)
    }

    public static func getActivityReadout(root: URL) async throws -> ActivityTailReadout {
        let read = try DurableFiles.tailPhysicalLines(
            DurableFiles.activityEventsPath(dataRoot: root), limit: .max, maxBytes: 1_048_576)
        let tail = (read?.lines ?? []).dropFirst(read?.leadingFragment == true ? 1 : 0).filter { bytes in
            guard let line = String(data: Data(bytes), encoding: .utf8) else { return true }
            return !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.suffix(200)
        guard !tail.isEmpty else { return ActivityTailReadout(records: [], malformedRowCount: 0) }

        let decoder = JSONDecoder.nativeAgent
        var records: [ActivityTailRecord] = []
        var malformedRowCount = 0
        for bytes in tail {
            let data = Data(bytes)
            guard String(data: data, encoding: .utf8) != nil,
                  let record = try? decoder.decode(ActivityTailRecord.self, from: data) else {
                malformedRowCount += 1
                continue
            }
            records.append(record)
        }
        return ActivityTailReadout(records: records, malformedRowCount: malformedRowCount)
    }
}
