import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import os
// Blueprint: | `LLMCallTelemetry+SessionUsage.swift` | `SessionUsageReceipt`: what the provider counted for a conversation's last request, one per provider and model in the session's file with the newest on top; `routeUsage` gives a route's held place and density from every conversation that feeds the request, each with the session it came from |

extension LLMCallTraceRecorder {
    static let sessionUsageSchema = "session.provider_usage.v1"

    package struct SessionUsageReceipt: Decodable, Sendable {
        fileprivate let schema: JSONValue?
        fileprivate let sessionId: JSONValue?
        package let provider: String
        package let model: String
        package let lastRequestInputTokens: Int
        package let requestCharacters: Int?
        package let pictureTokens: Int?
        package let previousTurnInputTokens: Int?
        package let turnInputDeltaTokens: Int?
        package let historyContextWindow: String?
        package let recordedAtEpochMicros: Int64?
        fileprivate let routes: [SessionUsageReceipt]?

        package var conversation: String? { sessionId?.stringValue }

        package var charactersPerToken: Double? {
            let textTokens = lastRequestInputTokens - (pictureTokens ?? 0)
            guard textTokens > 0, let requestCharacters, requestCharacters > 0 else { return nil }
            return Double(requestCharacters) / Double(textTokens)
        }

        fileprivate func serves(model: String, providerID: String?) -> Bool {
            provider == providerID && self.model.caseInsensitiveCompare(model) == .orderedSame
        }

        fileprivate var countsAreValid: Bool {
            [lastRequestInputTokens, requestCharacters, pictureTokens, previousTurnInputTokens].allSatisfy { ($0 ?? 0) >= 0 }
        }
    }

    package struct RouteUsage: Sendable {
        package let place: SessionUsageReceipt?
        package let density: SessionUsageReceipt?

        package func holding(_ place: SessionUsageReceipt?) -> RouteUsage { RouteUsage(place: place, density: density) }
    }

    static func sessionUsagePath(sessionId: String, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("session_state", isDirectory: true)
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("provider_usage.json")
    }

    package static func readSessionUsage(sessionId: String, model: String? = nil, providerID: String? = nil,
                                         dataRoot: URL) throws -> SessionUsageReceipt? {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ProviderRoutingError.configurationFailed("The session ID is invalid for a provider usage receipt.")
        }
        let path = sessionUsagePath(sessionId: id, dataRoot: dataRoot)
        guard let bytes = try ProviderStateValidation.dataIfPresent(at: path) else { return nil }
        let newest = try JSONDecoder().decode(SessionUsageReceipt.self, from: bytes)
        let receipt: SessionUsageReceipt
        if let model {
            guard let match = ([newest] + (newest.routes ?? [])).first(where: { $0.serves(model: model, providerID: providerID) }) else { return nil }
            receipt = match
        } else { receipt = newest }
        guard receipt.countsAreValid else {
            throw ProviderRoutingError.configurationFailed(
                "The provider usage receipt at \(path.path) has invalid counts. Repair it before measuring context.")
        }
        try checkSessionUsageIdentity(schema: receipt.schema?.stringValue, sessionId: receipt.sessionId?.stringValue,
                                      expectedSessionId: id, at: path)
        return receipt
    }

    package static func routeUsage(sessionIds: Set<String>, model: String, providerID: String?, dataRoot: URL) throws -> RouteUsage {
        let receipts = try sessionIds.compactMap {
            try readSessionUsage(sessionId: $0, model: model, providerID: providerID, dataRoot: dataRoot)
        }.sorted { ($0.recordedAtEpochMicros ?? 0) > ($1.recordedAtEpochMicros ?? 0) }
        return RouteUsage(place: receipts.first { $0.historyContextWindow != nil },
                          density: receipts.first { $0.charactersPerToken != nil })
    }

    private static func checkSessionUsageIdentity(schema: String?, sessionId: String?, expectedSessionId: String, at path: URL) throws {
        guard schema == sessionUsageSchema, sessionId == expectedSessionId else {
            throw ProviderRoutingError.configurationFailed(
                "The provider usage receipt at \(path.path) has the wrong schema or session. Repair it before measuring context.")
        }
    }

    struct SessionUsageReceiptWrite: Sendable {
        let path: URL
        let sessionId: String
        let value: [String: JSONValue]
    }

    actor SessionUsageReceiptWriter {
        static let shared = SessionUsageReceiptWriter()

        func write(_ pending: SessionUsageReceiptWrite) async {
            do {
                try await DurableFiles.withFileLock(pending.path) {
                    await self.writeLocked(pending)
                }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt lock failed: \(error)", level: .error)
            }
        }

        private static func order(_ receipt: [String: JSONValue]) -> Int64 {
            guard case .int(let order)? = receipt["recordedAtEpochMicros"] else { return 0 }
            return order
        }

        private static func sameRoute(_ a: [String: JSONValue], _ b: [String: JSONValue]) -> Bool {
            guard let first = a["model"]?.stringValue, let second = b["model"]?.stringValue else { return false }
            return first.caseInsensitiveCompare(second) == .orderedSame && a["provider"] == b["provider"]
        }

        private static func kept(_ pending: SessionUsageReceiptWrite) async throws -> [[String: JSONValue]] {
            let existing = try await DurableFiles.readJSON(pending.path, ifMissing: .object([:]))
            guard var newest = existing.objectValue else { throw CocoaError(.fileReadCorruptFile) }
            guard !newest.isEmpty else {
                guard try ProviderStateValidation.dataIfPresent(at: pending.path) == nil else { throw CocoaError(.fileReadCorruptFile) }
                return []
            }
            let others = newest.removeValue(forKey: "routes")
            let earlier = others?.arrayValue?.compactMap(\.objectValue) ?? []
            guard others == nil || earlier.count == others?.arrayValue?.count else { throw CocoaError(.fileReadCorruptFile) }
            let receipts = [newest] + earlier
            for receipt in receipts {
                let read = try JSONDecoder().decode(SessionUsageReceipt.self, from: JSONValue.object(receipt).serializedData(pretty: false))
                guard read.countsAreValid else { throw CocoaError(.fileReadCorruptFile) }
                try checkSessionUsageIdentity(schema: read.schema?.stringValue, sessionId: read.conversation,
                                              expectedSessionId: pending.sessionId, at: pending.path)
            }
            return receipts
        }

        private func writeLocked(_ pending: SessionUsageReceiptWrite) async {
            var receipts: [[String: JSONValue]]
            do {
                receipts = try await Self.kept(pending)
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt read failed; \(pending.path.path) is preserved: \(error)", level: .error)
                return
            }
            var next = pending.value
            if let at = receipts.firstIndex(where: { Self.sameRoute($0, next) }) {
                let previous = receipts.remove(at: at)
                guard Self.order(previous) <= Self.order(next) else { return }
                if case .int(let existingTokens)? = previous["lastRequestInputTokens"],
                   case .int(let pendingTokens)? = next["lastRequestInputTokens"] {
                    let turn = next["turnId"]
                    let baseline: Int64
                    if turn != nil, turn != .string("unknown"), previous["turnId"] == turn,
                       case .int(let preserved)? = previous["previousTurnInputTokens"] {
                        baseline = preserved
                    } else {
                        baseline = existingTokens
                    }
                    let (delta, overflow) = pendingTokens.subtractingReportingOverflow(baseline)
                    guard pendingTokens >= 0, !overflow else {
                        ModuleLog(category: "LLMCallTraceRecorder")("invalid input delta for \(pending.path.path); receipt preserved", level: .error)
                        return
                    }
                    next["previousTurnInputTokens"] = .int(baseline)
                    next["turnInputDeltaTokens"] = .int(delta)
                }
            }
            receipts.append(next)
            receipts.sort { Self.order($0) > Self.order($1) }
            var saved = receipts.removeFirst()
            if !receipts.isEmpty { saved["routes"] = .array(receipts.map(JSONValue.object)) }
            do {
                try await DurableFiles.writeJSON(.object(saved), to: pending.path)
                await MainActor.run {
                    NotificationCenter.default.post(SessionUsageDidChange(sessionID: pending.sessionId), subject: pending.sessionId as NSString)
                }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt write failed: \(error)", level: .error)
            }
        }
    }
}
