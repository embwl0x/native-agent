# Siri and notification actions

Use Siri or Shortcuts to reach the Mac agent, or act from a notification.
This page describes the entry points and where their replies and decisions go.
[Mobile alert delivery](apns-push.md)

## Siri on Mac

`NativeAgentShortcuts` advertises **Ask Your Agent**, Status, Doctor,
Approvals, Query Memory, Remember, and Pending Memory Proposals.
`ResidentAgentEntity` supplies the name from the saved persona. Say
“Ask [name] in NativeAgent,” “Tell NativeAgent's [name],” or “Ask my agent in
NativeAgent,” and give Siri the message when prompted.

`AskResidentAgentIntent` continues the anchored conversation or opens one
when needed, then waits for its reply. Query Memory and Remember reach the same
chat entry point. The local `intent:chat` origin goes through the turn's
authority checks. [Turn admission](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) ·
[Authority and receipts](ONE_DOOR.md#authority-and-receipts)

## iPhone and iPad

`NativeAgentMobileShortcuts` advertises these actions.

| Shortcut | Owner and result |
| --- | --- |
| Ask Your Agent | `MobileAskIntent` sends to the Mac through `MobileIntentRuntime` and waits for the reply. |
| Remember | `MobileRememberIntent` sends a memory request through the same chat path. |
| Approve | `MobileApproveIntent` uses `MobileIntentRuntime` to read the pending approval and synced Inbox action even with no phone scene open. It confirms and submits the exact row call. |
| Status | `MobileStatusIntent` reads synced Mac status. |
| Quick Ask | `MobileQuickAskIntent` opens Chat and focuses the composer. |
| Talk | `MobileTalkIntent` opens hands-free talk in the app. |

Ask, Remember, Approve, Status, and Talk declare authentication and use the
current pairing. Ask and Remember bind the pairing through signing and wait on
the original reply correlation. An explicit error, cancellation, or signed
rejection ends the request with that outcome. `MobileChatTerminal` treats
`incomplete` and a missing kind as unconfirmed, with the words received so
far. [Talk mode](mobile_companion.md#talk-mode)

`MobileNotificationActions` verifies the retained signed envelope and
current pairing before sending a notification Reply into its conversation.
A tap can open a conversation. Reply opens Chat before asking its queue to
accept the text. An accepted queue entry stays bound to that pairing, and
text from a failed send remains queued for recovery in Chat.

## Mac notification actions

`NativeAgentNotificationActions` registers foreground, authenticated
**Approve**, **Decline**, and **Reply** actions. `AttentionRouter` owns outbound
delivery. A banner tap navigates. For a response action,
`NativeAgentNotificationActions` calls `NativeAgentEngine.handleNotificationAction`.
The engine rereads the pending, reviewable approval before calling
`ApprovalDecisionAction`. Reply uses the notification's conversation, or
opens a new one when requested, and submits through normal composer admission.
[Experience and delivery](EXPERIENCE.md#delivery-and-face)
