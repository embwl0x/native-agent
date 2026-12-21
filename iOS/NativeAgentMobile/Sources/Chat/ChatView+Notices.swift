import SwiftUI
import UIKit
import Speech
import PhotosUI
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `ChatView+Notices.swift` | The chat's notices under its header (offline, sync, chat, voice and spoken reply), newest first in the phone's notice lane; the store's shared-item notice said in the user's words when this install has no shared storage, its cause kept for Diagnostics |

extension ChatView {
    var chatBanners: [AliveNoticeItem] {
        var banners: [AliveNoticeItem] = []
        if let offline = bridgeClient.offlineBannerMessage {
            banners.append(AliveNoticeItem(id: "offline", message: offline, systemImage: "wifi.slash"))
        }
        if let syncError = MacSyncErrorBannerPresentation.visibleMessage(
            syncError: sync.syncError, dismissedMessage: dismissedSyncError
        ) {
            banners.append(AliveNoticeItem(
                id: "sync", message: syncError, systemImage: "exclamationmark.icloud",
                dismissLabel: "Dismiss sync notice",
                action: ("Connection", { showsSyncConnection = true }),
                onDismiss: { dismissedSyncError = syncError }
            ))
        }
        if let error = store.errorBanner {
            banners.append(AliveNoticeItem(
                id: "chat", message: ChatNoticeWords.shown(error), systemImage: "exclamationmark.bubble",
                dismissLabel: "Dismiss chat notice",
                onDismiss: { store.dismissErrorBanner() }
            ))
        }
        if let voiceErr = voiceInput.error {
            banners.append(AliveNoticeItem(
                id: "voice", message: voiceErr, systemImage: "mic.slash",
                dismissLabel: "Dismiss voice input notice",
                action: voiceInput.errorNeedsSettings
                    ? ("Open Settings", { voiceInput.openSettings() })
                    : nil,
                onDismiss: { voiceInput.clearError() }
            ))
        }
        if let speechErr = voiceOutput.error {
            banners.append(AliveNoticeItem(
                id: "speech", message: speechErr, systemImage: "speaker.slash",
                dismissLabel: "Dismiss spoken reply notice",
                onDismiss: { voiceOutput.error = nil }
            ))
        }
        return banners
    }
}

enum ChatNoticeWords {
    static let sharingUnavailable = (try? SharedChatInbox.container()) == nil
    private static let sharedItemWaiting = "Shared item is still waiting: "
    private static let sharingWords = """
        Items shared from other apps can't reach me in this install of NativeAgent. Diagnostics on this iPhone has the cause.
        """

    static func shown(_ banner: String) -> String {
        sharingUnavailable && banner.hasPrefix(sharedItemWaiting) ? sharingWords : banner
    }

    @MainActor static func note(_ banner: String?) {
        guard let banner, shown(banner) != banner else { return }
        PhoneNoticeCauses.shared.noted(sharingWords, cause: banner)
    }
}
