import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatNotices.swift` | The chat's notices under its header (sync, chat, spoken reply, and a conversation that could not be read), newest first in the phone's notice lane; the store's shared-item notice said in the user's words when this install has no shared storage, its cause kept for Diagnostics |

struct ChatNotices: View {
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    private let sync = iCloudSyncEngine.shared
    @Environment(VoiceOutputController.self) private var voiceOutput
    @State private var dismissedSyncError: String?
    @State private var showsSyncConnection = false

    var body: some View {
        let notices = self.notices, unread = store.shownReadError
        VStack(spacing: NativeAgentSpacing.sm) {
            AliveNoticeLane(items: notices)
            if let unread { AliveNotice(message: unread, systemImage: "text.bubble", tone: .attention) }
        }
        .padding(.horizontal, AliveMetrics.pageInset)
        .padding(.bottom, notices.isEmpty && unread == nil ? 0 : NativeAgentSpacing.sm)
        .onChange(of: store.errorBanner, initial: true) { _, banner in ChatNoticeWords.note(banner) }
        .onChange(of: sync.syncError) { _, trouble in if trouble.trimmedNonEmpty == nil { dismissedSyncError = nil } }
        .sheet(isPresented: $showsSyncConnection, onDismiss: { transcript.controller?.visibilityChanged() }) {
            NavigationStack { SettingsViewFull(presentation: .sheet, opensConnection: true) }
                .macSyncErrorBanner()
        }
    }

    private var notices: [AliveNoticeItem] {
        var banners: [AliveNoticeItem] = []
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
        if let denied = PhoneRequests.shared.denied {
            banners.append(AliveNoticeItem(
                id: "permission", message: "\(denied.rawValue) access is off. You can allow it in \(PhoneDevice.name) Settings.",
                systemImage: "hand.raised", dismissLabel: "Dismiss permission notice",
                action: ("Open Settings", {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }),
                onDismiss: { PhoneRequests.shared.denied = nil }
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
        Items shared from other apps can't reach me in this install of NativeAgent. Diagnostics on this \(PhoneDevice.name) has the cause.
        """

    static func shown(_ banner: String) -> String {
        sharingUnavailable && banner.hasPrefix(sharedItemWaiting) ? sharingWords : banner
    }

    @MainActor static func note(_ banner: String?) {
        guard let banner, shown(banner) != banner else { return }
        PhoneNoticeCauses.shared.noted(sharingWords, cause: banner)
    }
}
