import Foundation
// Blueprint: | `NativeAgentDeepLinkSendHook.swift` | One-shot staging and delivery of launch text |

/// Retain launch text in-process to close the observer-registration race; consume once, without persistence or public URL routing.
@MainActor
enum NativeAgentDeepLinkSendHook {
    struct Staged: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    private static var pendingText: String?
    private static var acceptedLaunchArgument = false

    static func stageLaunchArguments(
        _ arguments: [String],
        notificationCenter: NotificationCenter = .default
    ) {
        guard !acceptedLaunchArgument,
              let index = arguments.firstIndex(of: "-sendTestMessage"),
              index + 1 < arguments.count
        else { return }
        let text = arguments[index + 1]
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        acceptedLaunchArgument = true
        stage(text, notificationCenter: notificationCenter)
    }

    static func stage(
        _ text: String,
        notificationCenter: NotificationCenter = .default
    ) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingText = text
        notificationCenter.post(Staged())
    }

    static func deliverPending(
        to store: ChatStore,
        client: MacBridgeClient,
        controls: ChatRuntimeControls,
        emitHaptic: Bool = true
    ) {
        guard let text = pendingText else { return }
        pendingText = nil
        store.send(
            text: text,
            client: client,
            controls: controls,
            emitHaptic: emitHaptic
        )
    }
}
