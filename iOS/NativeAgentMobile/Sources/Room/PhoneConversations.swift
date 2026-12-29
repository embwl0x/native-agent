import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneConversations.swift` | The conversations in the drawer: the main one, local drafts, the ones kept at hand and the rest by when they last moved; choosing one stands in it, and letting one go from hand says what the Mac answered |

@MainActor enum PhoneConversations {
    static func choose(_ id: String, client: PairedMacClient) {
        let store = ChatStore.shared
        guard !store.isSwitchingSession else { return }
        if id == iCloudSyncEngine.shared.chatAnchor?.cleanSessionId {
            MobileChatSelectionIntent.followMain()
            store.switchToMainSession(using: client)
        } else {
            MobileChatSelectionIntent.selectSession(id)
            store.switchSession(to: id, using: client)
        }
        PhoneRoom.shared.toConversation()
    }

    static func startNew() {
        ChatStore.shared.startNewSession()
        PhoneRoom.shared.ask(.compose)
    }

    static func letGo(_ id: String, client: PairedMacClient) async {
        let store = ChatStore.shared
        do {
            _ = try await iCloudSyncEngine.shared.unpinChatSession(sessionId: id)
            await iCloudSyncEngine.shared.refreshChatSessionListSnapshot()
            if store.selectedSessionID == id {
                MobileChatSelectionIntent.followMain()
                store.switchToMainSession(using: client)
            }
        } catch SyncError.responseUnconfirmed {
            SystemToastCenter.shared.push(info: "Still unpinning that conversation. Waiting for your Mac.")
        } catch {
            SystemToastCenter.shared.push(info: "Couldn't unpin that conversation: \(error.localizedDescription)")
        }
    }
}

struct PhoneConversationRows: View {
    private static let page = 12

    @Environment(PairedMacClient.self) private var client
    @State private var shown = PhoneConversationRows.page
    @State private var leaving: Set<String> = []
    private let sync = iCloudSyncEngine.shared
    private let store = ChatStore.shared

    var body: some View {
        let sessions = ConversationShelf.shared.conversations
        let main = sync.chatAnchor?.cleanSessionId ?? PhoneRoom.mainConversation
        let pinned = sync.sessionNavigation?.rows.filter(\.isPinned).map(\.session).filter { $0.id != main } ?? []
        let held = Set(pinned.map(\.id))
        let rest = sessions.filter {
            $0.archived != true && $0.id != main && !held.contains($0.id) && ($0.messageCount ?? 0) > 0 && $0.isWorkingConversation == false
        }
        .recentFirst()

        if let main {
            row(main, title: sessions.first { $0.id == main }?.displayTitle.trimmedNonEmpty ?? "Our conversation", symbol: "bubble.left.fill", at: nil)
        }
        if PhoneRoom.shared.isDrawerOpen || PhoneRoom.shared.showsDrawerColumn {
            let archived = sync.sessions.lazy.filter { $0.archived == true }.map(\.id)
            let published = held.union(rest.map(\.id)).union(archived).union([main].compactMap { $0 })
            ForEach(store.draftRows(excluding: published), id: \.id) { draft in
                row(draft.id, title: draft.title, symbol: "pencil", at: nil, draft: true)
            }
        }
        ForEach(pinned) { session in
            HStack(spacing: 0) {
                row(session.id, title: session.displayTitle, symbol: "pin.fill", at: nil)
                Button {
                    guard leaving.insert(session.id).inserted else { return }
                    Task {
                        await PhoneConversations.letGo(session.id, client: client)
                        leaving.remove(session.id)
                    }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(AlivePalette.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(leaving.contains(session.id))
                .accessibilityLabel("Unpin \(session.displayTitle)")
            }
        }
        ForEach(rest.prefix(shown)) { session in
            row(session.id, title: session.displayTitle, symbol: nil,
                at: UserDisplayFormatters.parseISOTimestamp(session.updatedAt ?? session.createdAt))
        }
        if rest.count > shown {
            Button("Show older") { shown += Self.page * 4 }
                .buttonStyle(.plain).font(.footnote).foregroundStyle(AlivePalette.secondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private func row(_ id: String, title: String, symbol: String?, at: Date?, draft: Bool = false) -> some View {
        let isShown = id == (store.selectedSessionID ?? sync.chatAnchor?.cleanSessionId)
        return Button { PhoneConversations.choose(id, client: client) } label: {
            PhoneDrawerLine(title: title, symbol: symbol, value: draft ? "Draft" : at.map { $0.formatted(.relative(presentation: .numeric)) }, isShown: isShown)
        }
        .buttonStyle(.plain)
        .disabled(store.isSwitchingSession)
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

struct PhoneDrawerLine: View {
    let title: String
    var detail: String?
    var symbol: String?
    var value: String?
    var isShown = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
            if let symbol {
                Image(systemName: symbol).font(.footnote).foregroundStyle(AlivePalette.secondary).frame(width: 22).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(isShown ? .semibold : .regular)).foregroundStyle(AlivePalette.text).lineLimit(2)
                if let detail { Text(detail).font(.footnote).foregroundStyle(AlivePalette.secondary).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: NativeAgentSpacing.sm)
            if let value { Text(value).font(.footnote).foregroundStyle(AlivePalette.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}
