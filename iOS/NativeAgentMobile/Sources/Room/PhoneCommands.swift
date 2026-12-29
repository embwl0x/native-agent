import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneCommands.swift` | The Mac's shortcuts on an iPad's or iPhone's keyboard: places, the search, a new conversation and what the composer does |

struct PhoneCommands: Commands {
    private let room = PhoneRoom.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { PhoneConversations.startNew() }.keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings\u{2026}") { room.open(PhoneThing(.settings(connection: false))) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .sidebar) {
            Button("Show or Hide the Drawer") { room.slideDrawer(open: !room.isDrawerOpen) }.keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandMenu("Go") {
            Button("Search") { room.search() }.keyboardShortcut("k")
            Divider()
            Button("Conversation") { room.toConversation() }.keyboardShortcut("1")
            Button("Table") { room.open(PhoneThing(.table(nil))) }.keyboardShortcut("2")
            Button("Memories") { room.open(PhoneThing(.page(.page("memories")))) }.keyboardShortcut("3")
            Button("Trust") { room.open(PhoneThing(.page(.page("trust")))) }.keyboardShortcut("4")
            Button("Diagnostics") { room.open(PhoneThing(.tool(.diagnostics))) }.keyboardShortcut("5")
            Divider()
            Button("Approvals") { room.open(PhoneThing(.page(.page("inbox")))) }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Inbox") { room.open(PhoneThing(.page(.page("inbox")))) }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Refresh") { Task { await Self.refresh() } }.keyboardShortcut("r")
        }
        CommandMenu("Chat") {
            Button("Find\u{2026}") { room.search() }.keyboardShortcut("f")
            Button("Write") { room.ask(.compose) }.keyboardShortcut("l")
            Button("Attach\u{2026}") { room.ask(.attach) }.keyboardShortcut("i")
            Button("Talk") {
                if room.front == nil && !room.isDrawerOpen { room.ask(.talk) }
                else { VoiceLine.shared.tap() }
            }.keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Stop") { room.ask(.stop) }.keyboardShortcut(".")
        }
    }

    @MainActor private static func refresh() async {
        let sync = iCloudSyncEngine.shared
        await sync.refreshLightweightSnapshots()
        await sync.refreshPages()
        if let group = PhoneRoom.shared.group { await sync.refreshSnapshotGroup(group) }
    }
}
