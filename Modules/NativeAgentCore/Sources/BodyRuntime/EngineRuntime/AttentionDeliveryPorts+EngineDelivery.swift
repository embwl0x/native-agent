// Blueprint: | `AttentionDeliveryPorts+EngineDelivery.swift` | Connect phone and engine attention delivery |

extension AttentionDeliveryPorts {
    public static func engineDelivery(phone: @escaping AttentionRouter.PhoneSender) -> AttentionDeliveryPorts {
        AttentionDeliveryPorts(
        phone: phone,
        telegram: { token, destination, text in
            await TelegramPollLoop.notificationOutcome(token, destination, text)
        },
        slack: { input, dataRoot in
            await SlackWebAPI.notificationOutcome(input: input, dataRoot: dataRoot)
        },
        telegramApproval: { id, chat, root in
            await ApprovalChatCards.deliverAttentionPrompt(id: id, chatId: chat, interactions: NativeAgentEngine.forRoot(root).interactions)
        }
    )
    }
}
