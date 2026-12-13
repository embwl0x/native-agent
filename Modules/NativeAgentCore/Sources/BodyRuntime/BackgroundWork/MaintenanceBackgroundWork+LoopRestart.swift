import Foundation
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWork+LoopRestart.swift` | Reload maintenance loops and resolve restart failures |

public extension MaintenanceBackgroundWork {
    static let hotReloadableLoopIDs: Set<String> = [
        "telegram_poll", "slack_socket_mode", "doctor_auto_run",
    ]

    @discardableResult
    static func restartLoop(
        id: String,
        manager: SenseCore.BackgroundLoopLifetimes,
        replacementLoop: @escaping @Sendable (String) -> LoopRegistration?
    ) async -> LoopRestartOutcome {
        guard hotReloadableLoopIDs.contains(id) else {
            let registered = await manager.registered().contains(id)
            return registered ? .requiresRelaunch(loopId: id) : .unknown(loopId: id)
        }
        switch await manager.restartLoop(id: id, newLoop: { replacementLoop(id) }) {
        case .registered(.enabled): return .restarted(loopId: id)
        case .registered(.disabled(_, let reason)), .registered(.unreadable(_, let reason)):
            return .unavailable(loopId: id, reason: loopFailureCause(reason))
        case .removed: return .unknown(loopId: id)
        case .deferred: return .unavailable(loopId: id, reason: "Its configuration is queued for startup.")
        case .interrupted: return .unavailable(loopId: id, reason: "The replacement did not complete.")
        }
    }

    static func fileLoopFailureNotice(dataRoot: URL, loopId: String, error: String) async {
        let fix = loopSettingFix(loopId: loopId, error: error)
        await DoctorReadout.recordReadings([CheckResult(source: fix?.step ?? "Background loop registration: " + loopId,
            id: DoctorLoopRecovery.checkPrefix + loopId, title: "Background loop: " + DoctorPlainCopy.friendlyLoopName(loopId),
            status: fix?.ask == nil ? "unmeasured" : "fail", detail: loopFailureCause(error),
            human_action: fix?.step, ask: fix?.ask, owner: nil)], dataRoot: dataRoot)
    }

    static func loopFailureCause(_ error: String) -> String {
        if isTelegramTokenRejected(error) { return "Telegram rejected the bot token" }
        var text = NativeAppSecretRedactor.redactText(error)
        if let match = text.range(of: #"Code=-?\d+ \\?"[^"\\]+"#, options: .regularExpression),
           let quote = text[match].firstIndex(of: "\"") {
            text = String(text[text.index(after: quote)..<match.upperBound])
        }
        text = text.components(separatedBy: " UserInfo=")[0]
            .components(separatedBy: .newlines)[0]
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if text.hasPrefix("timeout after ") {
            return "a run did not finish within its \(text.dropFirst("timeout after ".count)) limit"
        }
        return text.isEmpty ? "it reported no reason" : String(text.prefix(160))
    }

    static func isTelegramTokenRejected(_ error: String) -> Bool {
        error.lowercased().contains("telegram") && error.contains("notConfigured")
    }

    static func loopSettingFix(loopId: String, error: String) -> (step: String, ask: DoctorAskKind?)? {
        let e = error.lowercased()
        if loopId == "offdisk_backup", e.contains("backup-cadence part failed (") { return (backupCadenceRepairStep, nil) }
        if loopId == "offdisk_backup", e.contains("icloud drive") { return (DoctorLoopHealth.iCloudDriveStep, .permission) }
        if loopId == "telegram_poll", isTelegramTokenRejected(error) || e.contains("unauthoriz") || e.contains("token") {
            return ("Telegram → Bot token → Bot token, then Save.", .signIn)
        }
        if loopId == "slack_socket_mode", e.contains("auth") || e.contains("token") {
            return ("Connectors → Slack → Bot or user token and App token, to chat with me in Slack → Save token.", .signIn)
        }
        if e.contains("no space left") { return ("System Settings → General → Storage: review files and choose what to remove.", .permission) }
        if e.contains("permission denied") || e.contains("not permitted") {
            return ("Give this user read and write access to NativeAgent's data folder in Finder → Get Info → Sharing & Permissions.", .permission)
        }
        return nil
    }

    @discardableResult
    static func resolveLoopFailureNotice(
        dataRoot: URL, loopId: String, healthyAt: Date
    ) async -> Bool {
        let checkID = DoctorLoopRecovery.checkPrefix + loopId
        do {
            return try await ExperienceStore.at(dataRoot).settleRepairsIfOlder(operation: "doctor.check:" + checkID, olderThan: healthyAt,
                evidence: .init(source: "doctor", id: UUID().uuidString + ":" + checkID))
        } catch { return false }
    }
}
