import PersistenceCore
import Foundation
import MacNerves
import NativeAgentShared
// Blueprint: | `MacChatTurnApproval.swift` | canonical turn approval projection, card visibility and inline authority state |

public enum TurnApprovalRead {
    public static func approval(
        sessionId: String,
        turnStartedAt: Date,
        approvals: [ApprovalRecord],
        requester: (String) -> String?,
        parseTimestamp: (String) -> Date?
    ) -> MacChatTurnCardApproval? {
        guard !sessionId.isEmpty else { return nil }

        let candidates: [(row: ApprovalRecord, requestedAt: Date)] = approvals.compactMap { row in
            guard row.chatOriginSessionId == sessionId,
                  let timestamp = (row.lastRequestedAt ?? row.createdAt).trimmedNonEmpty,
                  let requestedAt = parseTimestamp(timestamp),
                  requestedAt >= turnStartedAt else { return nil }
            return (row, requestedAt)
        }
        guard !candidates.isEmpty else { return nil }

        let chosen = candidates
            .map { (candidate: $0, outcome: $0.row.decidedByPersonsWord ? ApprovalRequest.Outcome.approved
                : ApprovalRequest.Outcome(status: $0.row.status, decision: $0.row.decision)) }
            .sorted { lhs, rhs in
                let lhsPending = lhs.outcome == .pending
                let rhsPending = rhs.outcome == .pending
                if lhsPending != rhsPending { return lhsPending }
                if lhs.candidate.requestedAt != rhs.candidate.requestedAt {
                    return lhs.candidate.requestedAt > rhs.candidate.requestedAt
                }
                return lhs.candidate.row.id < rhs.candidate.row.id
            }
            .first

        guard let chosen else { return nil }
        return MacChatTurnCardApproval(
            approvalId: chosen.candidate.row.id,
            act: displayAction(chosen.candidate.row),
            reason: chosen.candidate.row.reason.trimmedNonEmpty.map {
                ToolActivityPresentation.approvalText(
                    ApprovalActionText.reason($0, tool: chosen.candidate.row.action),
                    tool: chosen.candidate.row.action
                )
            },
            inputSummary: inputSummary(chosen.candidate.row),
            requester: requester(chosen.candidate.row.title),
            outcome: chosen.outcome
        )
    }

    private static let inputSummaryLimit = 120

    private static let preferredInputKeys = [
        "path", "file_path", "filepath", "paths", "directory", "dir",
        "to", "recipient", "recipients", "chat_id", "channel",
        "command", "cmd", "script", "url", "endpoint",
        "query", "pattern", "name", "title", "text", "message", "body",
    ]

    private static func inputSummary(_ row: ApprovalRecord) -> String? {
        guard let raw = row.payloadPreview.trimmedNonEmpty else { return nil }
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let parsed = object as? [String: Any]
        else {
            return redactedLine(raw)
        }
        let fields = (chatApprovalInput(parsed) ?? parsed)
            .filter { !ApprovalActionText.isInternalField($0.key) }
        let ordered = preferredInputKeys.compactMap { key -> (String, Any)? in
            guard let match = fields.first(where: {
                $0.key.lowercased() == key && !isSecretKey($0.key)
            }) else { return nil }
            return (match.key, match.value)
        }
        let fallback = fields
            .filter { !isSecretKey($0.key) }
            .sorted { $0.key < $1.key }
        for (key, value) in ordered + fallback {
            guard let scalar = scalarText(value) else { continue }
            return redactedLine(value is [String: Any] ? "\(key.replacingOccurrences(of: "_", with: " ")): \(scalar)" : scalar)
        }
        return nil
    }

    private static func chatApprovalInput(_ fields: [String: Any]) -> [String: Any]? {
        guard fields["kind"] as? String == "chat_tool_approval",
              let input = fields["input"] as? [String: Any]
        else { return nil }
        return input
    }

    private static func isSecretKey(_ key: String) -> Bool {
        NativeAppSecretRedactor.isSecretArgName(key)
    }

    private static func scalarText(_ value: Any) -> String? {
        switch value {
        case let text as String: return text.trimmedNonEmpty
        case let number as NSNumber: return number.stringValue
        case let nested as [String: Any]:
            return (nested.keys.filter {
                !ApprovalActionText.isInternalField($0) && !isSecretKey($0)
            }.sorted().joined(separator: ", ")).trimmedNonEmpty
                .map { "{\($0)}" }
        default: return nil
        }
    }

    private static func redactedLine(_ line: String) -> String? {
        let raw = NativeAppSecretRedactor.redactText(line)
        var flattened = ""
        flattened.reserveCapacity(min(raw.utf8.count, inputSummaryLimit * 4))
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let isSpace = scalar == " " || CharacterSet.whitespacesAndNewlines.contains(scalar)
            if isSpace {
                if !lastWasSpace, !flattened.isEmpty { flattened.append(" ") }
                lastWasSpace = true
                continue
            }
            guard !CharacterSet.controlCharacters.contains(scalar) else { continue }
            lastWasSpace = false
            flattened.unicodeScalars.append(scalar)
            if flattened.count > inputSummaryLimit { break }
        }
        let trimmed = flattened.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > inputSummaryLimit else { return trimmed }
        return String(trimmed.prefix(inputSummaryLimit)) + "\u{2026}"
    }

    private static func displayAction(_ row: ApprovalRecord) -> String {
        row.call?.act ?? row.action.trimmedNonEmpty.map(ToolActivityPresentation.title) ?? row.title.trimmedNonEmpty ?? "this action"
    }
}
