import Foundation
import Observation
import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneDrawer.swift` | The drawer: the table and recent things, the conversations and the agent, with one search under the thumb over all three |

struct PhoneDrawer: View {
    @State private var query = ""
    @State private var recent: [PhoneRecent] = []
    @FocusState private var searches: Bool
    private let sync = iCloudSyncEngine.shared
    private let room = PhoneRoom.shared

    private struct RecentRequest: Equatable {
        let zone: String?
        let pairing: String?
        let front: UUID?
    }

    private var recentRequest: RecentRequest? {
        guard room.isDrawerOpen || room.showsDrawerColumn || room.drawerDrag > 0 else { return nil }
        return RecentRequest(zone: PhoneHand.shared.hold?.zone, pairing: sync.pairingFingerprint, front: room.front?.id)
    }

    var body: some View {
        let request = recentRequest
        ScrollView {
            LazyVStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
                if let words = query.trimmedNonEmpty { PhoneSearchResults(words: words, recent: recent) } else { everything }
            }
            .padding(.horizontal, AliveMetrics.pageInset)
            .padding(.vertical, NativeAgentSpacing.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaInset(edge: .bottom, spacing: NativeAgentSpacing.sm) {
            AliveSearchField(prompt: "Search", text: $query)
                .focused($searches)
                .padding(.horizontal, AliveMetrics.pageInset)
                .padding(.bottom, NativeAgentSpacing.sm)
        }
        .background { AliveRoom() }
        .phoneFaceStyle()
        .onChange(of: PhoneHand.shared.hold?.zone) {
            recent = []
            query = ""
        }
        .task(id: request) {
            guard let request else { return searches = false }
            guard let pairing = request.pairing, let held = PhoneHand.shared.hold,
                  AgentNameCache.fingerprint(held.secret) == pairing else { recent = []; return }
            let opened = await MadeShelf.shared.recent(pairing: pairing)
            for await gathered in Observations({ PhoneRecent.gather(opened: opened) }) {
                guard !Task.isCancelled, request == recentRequest else { return }
                if recent != gathered { recent = gathered }
            }
        }
        .onChange(of: room.isSearchAsked, initial: true) { _, asked in
            guard asked else { return }
            room.isSearchAsked = false
            searches = true
        }
    }

    @ViewBuilder private var everything: some View {
        section(ShellSurface.desk.title(agentName: "", simple: true)) {
            if let table = MobileDeskBoard.standingTable {
                PhoneOpens(PhoneThing(.table(nil))) {
                    MobileTableSlice(block: table) { _ in }.allowsHitTesting(false)
                }
                .accessibilityLabel("The table")
            } else {
                Text("The table hasn't reached this iPhone yet.").font(.footnote).foregroundStyle(AlivePalette.secondary)
            }
            PhoneOpens(PhoneThing(.page(.page("today")))) { PhoneDrawerLine(title: "Today", detail: sync.faces["today"]?.face?.line, symbol: "sun.max") }
            PhoneOpens(PhoneThing(.page(.page("inbox")))) {
                PhoneDrawerLine(title: "Inbox", symbol: "tray", value: waiting > 0 ? "\(waiting) waiting" : nil)
            }
        }
        if !recent.isEmpty {
            section("Recent things") {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: NativeAgentSpacing.md) {
                        ForEach(recent.prefix(24)) { PhoneRecentTile(recent: $0) }
                    }
                }
                .scrollClipDisabled()
            }
        }
        section("Conversations", startsNew: true) { PhoneConversationRows() }
        section(sync.displayName(fallback: "Agent")) {
            PhoneOpens(PhoneThing(.agent)) {
                PhoneDrawerLine(title: "Who I am", detail: "Memories, personality, dreams, and what I can do", symbol: "person.crop.circle")
            }
            PhoneOpens(PhoneThing(.settings(connection: false))) {
                PhoneDrawerLine(title: "Settings", detail: "This iPhone and its link to your Mac", symbol: "gearshape")
            }
        }
    }

    private var waiting: Int { WaitingCard.rows(sync).count }

    private var newChat: some View {
        Button { PhoneConversations.startNew() } label: {
            Label("New chat", systemImage: "square.and.pencil").labelStyle(.iconOnly).foregroundStyle(AlivePalette.text)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ChatStore.shared.isSwitchingSession)
    }

    private func section(_ title: String, startsNew: Bool = false, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(AlivePalette.secondary).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if startsNew { newChat }
            }
            rows()
        }
    }
}
