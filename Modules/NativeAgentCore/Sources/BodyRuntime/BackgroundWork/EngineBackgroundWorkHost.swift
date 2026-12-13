import Foundation
import MacNerves
// Blueprint: | `EngineBackgroundWorkHost.swift` | Platform effects supplied to resident background work |

public protocol EngineBackgroundWorkHost: Sendable {
    @MainActor var activityWatch: ActivityWatchController { get }
    var approvals: ApprovalExecution { get }
    var attention: AttentionRouter { get }
    func runAutoDoctor(checks: DoctorChecks, dataRoot: URL) async throws -> DoctorReport
    func makeCompletionSender(dataRoot: URL, silentTelegram: Bool, requestedResultDeliveryID: String?, authorizeTelegramReply: @escaping @Sendable (
        TelegramConfig, Int) -> Bool) -> any AgentBridgeCompletionSending
    var speechPermission: SpeechPermissionSnapshot { get }
    func requestSpeechPermissionIfNotDetermined() async -> SpeechPermissionSnapshot
    var voiceName: String { get }
    var agentSubject: String { get }
}
