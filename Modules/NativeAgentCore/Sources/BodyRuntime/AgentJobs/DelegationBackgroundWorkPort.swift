import Foundation
import NativeAgentCore
// Blueprint: | `DelegationBackgroundWorkPort.swift` | Delegation delivery and reconciliation effects |

public protocol DelegationBackgroundWorkPort: BackgroundWorkNotificationPort {
    func reconcileReplyDeliveries(dataRoot: URL) async throws
    func retryRequestedResults(dataRoot: URL) async throws
    var agentSubject: String { get }
    func observeMotorActionState(_ model: MotorActionReadModel) async
    func reconcileAgentConversations() async throws
    func stopAgentConversations() async
}
