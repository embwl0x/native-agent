import Foundation
import MindCore
import MacNerves
import NativeAgentShared
import PersistenceCore
// Blueprint: | `EngineCognitionModels.swift` | `LivingStatusSnapshot` and `DreamReport` completion and status interpretation |

public struct LivingStatusSnapshot: Sendable, Equatable {
    public var posture: String
    public var postureStatus: String
    public var bodyState: String
    public var behaviorLine: String
    public var deskSummary: String
    public var approvalsSummary: String
    public var lastDreamSummary: String

    public static func make(
        organism: OrganismSnapshot,
        activeDeskCount: Int,
        blockedDeskCount: Int,
        ownerWaiting: Int,
        pendingApprovals: Int,
        latestDream: DreamDiary
    ) -> LivingStatusSnapshot {
        let needsUser = ownerWaiting > 0
        let needsAttention = !needsUser && (
            blockedDeskCount > 0 || LivingAttentionPolicy.organismNeedsAttention(organism)
        )
        let posture = Self.posture(for: organism)
        let behaviorLine = Self.behaviorLine(for: organism)
        return LivingStatusSnapshot(
            posture: posture,
            postureStatus: (needsUser || needsAttention) ? "warn" : (organism.enabled ? "ok" : "disabled"),
            bodyState: Self.bodyState(for: organism),
            behaviorLine: behaviorLine,
            deskSummary: Self.deskSummary(active: activeDeskCount, blocked: blockedDeskCount),
            approvalsSummary: pendingApprovals > 0
                ? "\(pendingApprovals) approval\(pendingApprovals == 1 ? "" : "s") pending" : "no approvals pending",
            lastDreamSummary: (latestDream.unreadableEntries ?? 0) > 0 ? "latest dream entry unreadable"
                : latestDream.entries.first.map { "last dream \($0.date)" } ?? "no dream entry yet"
        )
    }

    private static func posture(for organism: OrganismSnapshot) -> String {
        guard organism.enabled else { return "Quiet" }
        let body = organism.bodySchema
        let chemical = organism.chemicalState
        if !body.providersHealthy || !body.toolHandsAvailable || chemical.vigilance > 0.35 { return "Careful" }
        if chemical.urgency > 0.35 { return "Urgent" }
        if chemical.fatigue > 0.35 || body.resourcePressure != .nominal { return "Tired" }
        if chemical.warmth > 0.35 || chemical.tenderness > 0.30 { return "Warm" }
        if chemical.curiosity > 0.35 || chemical.novelty > 0.35 { return "Curious" }
        if chemical.coherence > 0.56 && chemical.confidence > 0.55 { return "Integrated" }
        return "Steady"
    }

    private static func bodyState(for organism: OrganismSnapshot) -> String {
        guard organism.enabled else { return "body kernel off" }
        let body = organism.bodySchema
        if !body.macAwake { return "resting" }
        if !body.providersHealthy || !body.toolHandsAvailable { return "provider/tool brittle" }
        if !body.iPhoneReachable { return "phone reachability unconfirmed" }
        if body.notificationPathHealthy == false { return "phone delivery failed" }
        if !body.memoryHealthy { return "memory brittle" }
        if !body.dreamHealthy { return "dreams need attention" }
        if !body.approvalChannelsOpen { return "approval path closed" }
        if body.resourcePressure != .nominal { return "resource tight" }
        if body.notificationPathHealthy == nil { return "phone delivery unconfirmed" }
        return "body steady"
    }

    private static func behaviorLine(for organism: OrganismSnapshot) -> String {
        guard organism.enabled else { return "behavior posture off" }
        guard let posture = OrganismBehaviorPosture.from(snapshot: organism) else {
            return "behavior posture quiet"
        }
        return sanitized(posture.summaryLine)
    }

    private static func deskSummary(active: Int, blocked: Int) -> String {
        let activeText = "\(max(0, active)) desk item\(active == 1 ? "" : "s")"
        guard blocked > 0 else { return activeText }
        return "\(activeText), \(blocked) blocked"
    }

    private static func sanitized(_ value: String) -> String {
        let oneLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = oneLine.lowercased()
        let home = NSHomeDirectory().lowercased()
        let blockedFragments = [
            ["api", "key"].joined(separator: "_"),
            ["api", "key"].joined(),
            "authorization:",
            ["bear", "er "].joined(),
            ["token", "="].joined(),
            ["to", "ken:"].joined(),
            "secret",
            ["sk", ""].joined(separator: "-"),
            ["xox", "b-"].joined(),
            ["xa", "pp", "-"].joined(),
        ]
        if (!home.isEmpty && lower.contains(home)) || blockedFragments.contains(where: lower.contains) {
            return "private body cue hidden"
        }
        guard oneLine.count > 160 else { return oneLine }
        return String(oneLine.prefix(157)) + "..."
    }
    public init(
        posture: String,
        postureStatus: String,
        bodyState: String,
        behaviorLine: String,
        deskSummary: String,
        approvalsSummary: String,
        lastDreamSummary: String
    ) {
        self.posture = posture
        self.postureStatus = postureStatus
        self.bodyState = bodyState
        self.behaviorLine = behaviorLine
        self.deskSummary = deskSummary
        self.approvalsSummary = approvalsSummary
        self.lastDreamSummary = lastDreamSummary
    }

}

extension DreamReport {
    public static func completionFailure(_ result: [String: Any]) -> String? {
        let errors = result["errors"] as? [String] ?? []
        guard DoctorReadout.boolValue(result["ok"]) == true, errors.isEmpty else {
            return errors.isEmpty ? "The dream run did not complete successfully." : errors.joined(separator: "; ")
        }
        return nil
    }

    public static func statusText(_ result: [String: Any]) -> String {
        let entries = DoctorReadout.intValue(result["entriesWritten"]) ?? 0
        let disabled = DoctorReadout.boolValue(result["disabled"]) ?? false
        if disabled { return "Dream cycle disabled" }
        if let reason = result["skipReason"] as? String {
            switch reason {
            case "already_running": return "A dream cycle is already running"
            case "no_new_material": return "No new material to dream about"
            default: return "Dream cycle skipped: \(reason)"
            }
        }
        if entries <= 0 { return "Dream cycle wrote no entries" }
        return entries == 1 ? "Dream cycle wrote 1 entry" : "Dream cycle wrote \(entries) entries"
    }
}
