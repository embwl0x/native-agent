import NativeAgentShared
import SwiftUI
import UserNotifications
// Blueprint: | `ContentView.swift` | The phone's shell: the conversation as the whole screen with its drawer, both standing side by side with the opened thing on a wide one, and the app's own upkeep while it is on screen |

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(ChatStore.self) private var chatStore
    @Environment(PairingStore.self) private var pairingStore
    @Environment(PairedMacClient.self) private var bridgeClient
    @Environment(VoiceOutputController.self) private var voiceOutput
    @AppStorage(NativeAgentAppearance.storageKey) private var appearance = NativeAgentAppearance.system.rawValue
    @State private var hasOpenedInitialScreen = false
    private let room = PhoneRoom.shared
    private let voiceLine = VoiceLine.shared
    private let sync = iCloudSyncEngine.shared

    private var waitingCount: Int? {
        guard let overview = sync.workOverview, overview.unavailable.isEmpty else { return nil }
        return overview.needsYouCount
    }

    private static var initialScreen: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-initialTab"), args.indices.contains(index + 1) else { return nil }
        return args[index + 1].lowercased()
    }

    var body: some View {
        upkeep
            .onChange(of: pairingStore.iCloudPairingSecret) { _, _ in
                voiceLine.leave("The pairing with your Mac changed before these words were sent.")
            }
            .task { await PhoneRequests.shared.resume() }
            .task {
                guard !hasOpenedInitialScreen else { return }
                hasOpenedInitialScreen = true
                if let screen = Self.initialScreen { room.open(screen: screen) }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                room.settle()
                openSharedChatIfNeeded()
                Task { await PhoneRequests.shared.resume() }
            }
    }

    private var upkeep: some View {
        screen
            .onAppear {
                room.dress = dress
                openSharedChatIfNeeded()
            }
            .onChange(of: room.group, initial: true) { _, group in
                sync.foregroundSnapshotGroup = group
                if group == .advanced { Task { await sync.refreshSnapshotGroup(.advanced) } }
            }
            .onChange(of: sync.approvals) { _, _ in
                Task { await pruneActivityNotifications() }
            }
            .onChange(of: waitingCount, initial: true) { _, count in
                if let count { sync.showBadge(count) }
            }
            .onChange(of: sync.inboxItems) { _, _ in
                Task { await pruneActivityNotifications() }
            }
            .task {
                guard PhoneDestinations.shared.pending == nil else { return }
                await sync.refreshActivitySnapshot()
                await pruneActivityNotifications()
            }
    }

    private var screen: some View {
        HStack(spacing: 0) {
            if room.showsDrawerColumn {
                PhoneDrawer().frame(width: PhoneRoom.columnWidth).transition(.move(edge: .leading))
                hairline
            }
            PhoneDrawerSlide { ChatView() }
            if room.isWide, let thing = room.front {
                hairline
                PhoneThingView(thing: thing)
                    .id(thing.id)
                    .frame(width: max(380, (room.width - (room.showsDrawerColumn ? PhoneRoom.columnWidth : 0)) * 0.52))
                    .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room.width = $0 }
        .onChange(of: sizeClass, initial: true) { _, size in room.becomes(wide: size == .regular) }
        .tint(AlivePalette.text)
        .environment(\.symbolVariants, .none)
        .environment(\.faceRouter, room.router)
        .phoneFront(nil)
        .environment(\.layoutDirection, TranscriptDirection.layout)
    }

    private var hairline: some View {
        Rectangle().fill(AlivePalette.hairline).frame(width: NativeAgentMobileTheme.Layout.hairline).ignoresSafeArea()
            .accessibilityHidden(true)
    }

    private var dress: (AnyView) -> AnyView {
        { [appearance = $appearance, pairingStore = self.pairingStore, bridgeClient = self.bridgeClient, chatStore = self.chatStore,
           voiceOutput = self.voiceOutput] view in
            AnyView(PhoneDressed(appearance: appearance, content: view)
                .environment(pairingStore)
                .environment(bridgeClient)
                .environment(chatStore)
                .environment(voiceOutput)
                .environment(\.symbolVariants, .none)
                .environment(\.faceRouter, PhoneRoom.shared.router))
        }
    }

    private func openSharedChatIfNeeded() {
        Task {
            do {
                if try await Task.detached(priority: .utility) { try !SharedChatInbox.pendingFiles().isEmpty }.value { room.converse() }
            } catch {
                chatStore.errorBanner = PhoneNoticeCauses.shared.noted(
                    "I couldn't check for items shared to me from other apps. Diagnostics on this iPhone has the cause.",
                    cause: "Sharing is unavailable: \(error.localizedDescription)")
            }
        }
    }

    private func pruneActivityNotifications() async {
        guard !Task.isCancelled, PhoneDestinations.shared.pending == nil,
              sync.inboxSnapshotLoaded || sync.approvalsSnapshotLoaded else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        guard !Task.isCancelled, PhoneDestinations.shared.pending == nil else { return }
        let idsToRemove = NativeAgentActivityNotificationCleaner.notificationIDsToRemove(
            inboxItems: sync.inboxSnapshotLoaded ? sync.inboxItems : [],
            approvals: sync.approvalsSnapshotLoaded ? sync.approvals : [],
            deliveredNotifications: delivered
        )
        if !idsToRemove.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: idsToRemove)
        }
    }
}

private struct PhoneDressed: View {
    @Binding var appearance: String
    let content: AnyView

    var body: some View {
        content.preferredColorScheme(NativeAgentAppearance.resolved(appearance).colorScheme)
    }
}
