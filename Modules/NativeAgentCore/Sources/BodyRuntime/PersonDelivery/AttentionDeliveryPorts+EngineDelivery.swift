import Foundation
import NativeAgentShared
// Blueprint: | `AttentionDeliveryPorts+EngineDelivery.swift` | Connect phone and engine attention delivery |

extension AttentionDeliveryPorts {
    public static func engineDelivery(phone: @escaping AttentionRouter.PhoneSender, isOnPhone: @escaping @Sendable (String) -> Bool,
                                      phoneTouched: @escaping @Sendable () -> Date?,
                                      phoneReturned: @escaping @Sendable () -> Date?,
                                      withdraw: @escaping @Sendable ([KnownWord]) async throws -> Void) -> AttentionDeliveryPorts {
        AttentionDeliveryPorts(
        phone: phone,
        isOnPhone: isOnPhone,
        phoneTouched: phoneTouched,
        phoneReturned: phoneReturned,
        withdraw: withdraw,
        telegram: { token, destination, text, file in
            await TelegramPollLoop.sendNotification(token, destination, text, carrying: file)
        },
        slack: { input, file, dataRoot in
            await SlackWebAPI.sendNotification(input: input, carrying: file, dataRoot: dataRoot)
        },
        telegramApproval: { id, chat, root in
            await ApprovalChatCards.deliverAttentionPrompt(id: id, chatId: chat, interactions: NativeAgentEngine.forRoot(root).interactions)
        }
    )
    }
}
