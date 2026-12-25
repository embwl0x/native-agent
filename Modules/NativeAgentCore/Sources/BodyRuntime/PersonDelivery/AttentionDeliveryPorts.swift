import Foundation
import PersistenceCore
// Blueprint: | `AttentionDeliveryPorts.swift` | Host ports classify delivery and say what became of the file that went with the words; phone receipts never imply acceptance |

public struct AttentionDeliveryPorts: Sendable {
    struct PhoneResult: Sendable {
        let outcome: NotificationDeliveryOutcome
        let receipt: MobileNotificationDeliveryReceipt?
    }
    public struct Sent: Sendable {
        let outcome: NotificationDeliveryOutcome
        let file: CarriedFile?
        init(_ outcome: NotificationDeliveryOutcome, file: CarriedFile? = nil) {
            self.outcome = outcome
            self.file = file
        }

        static func after(_ said: Int, of words: Int, ending: NotificationDeliveryOutcome, file: CarriedFile?) -> Sent {
            if words > 0, said >= words { return .init(.delivered, file: file) }
            guard said > 0, case .notDelivered(let reason) = ending else {
                return .init(ending, file: ending == .delivered ? file : nil)
            }
            return .init(.unknown(sent: true, reason: "\(said) of \(words) messages arrived and the rest did not: \(reason)"))
        }
    }
    public typealias TelegramSender = @Sendable (
        _ botToken: String, _ destination: TelegramDestination, _ text: String, _ file: String?
    ) async -> Sent

    public typealias SlackSender = @Sendable (
        _ input: [String: JSONValue], _ file: String?, _ dataRoot: URL
    ) async -> Sent

    public typealias TelegramApprovalSender = @Sendable (
        _ approvalID: String, _ chatID: Int, _ dataRoot: URL
    ) async -> NotificationDeliveryOutcome

    let phone: @Sendable ([String: String]) async -> PhoneResult
    let isOnPhone: @Sendable (String) -> Bool
    let phoneTouched: @Sendable () -> Date?
    let phoneReturned: @Sendable () -> Date?
    let withdraw: @Sendable ([KnownWord]) async throws -> Void
    let telegram: TelegramSender
    let slack: SlackSender
    let telegramApproval: TelegramApprovalSender

    public init(
        phone: @escaping AttentionRouter.PhoneSender,
        isOnPhone: @escaping @Sendable (String) -> Bool,
        phoneTouched: @escaping @Sendable () -> Date?,
        phoneReturned: @escaping @Sendable () -> Date?,
        withdraw: @escaping @Sendable ([KnownWord]) async throws -> Void,
        telegram: @escaping TelegramSender,
        slack: @escaping SlackSender,
        telegramApproval: @escaping TelegramApprovalSender
    ) {
        self.phone = { info in
            do {
                let receipt = try await phone(info)
                return PhoneResult(outcome: receipt.notificationOutcome, receipt: receipt)
            } catch let failure as NotificationDeliveryFailure {
                return PhoneResult(outcome: failure.outcome, receipt: nil)
            } catch {
                return PhoneResult(outcome: .unknown(sent: true, reason: error.localizedDescription), receipt: nil)
            }
        }
        self.isOnPhone = isOnPhone
        self.phoneTouched = phoneTouched
        self.phoneReturned = phoneReturned
        self.withdraw = withdraw
        self.telegram = telegram
        self.slack = slack
        self.telegramApproval = telegramApproval
    }
}
