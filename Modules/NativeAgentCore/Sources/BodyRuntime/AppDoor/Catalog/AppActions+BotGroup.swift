import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+BotGroup.swift` | Bot action declarations |

extension AppActions {
    static func botGroup() throws -> [AppAction] {
        try [
        .fold("bot_list", "bots", examples: [["details": .bool(true)]], read: true),
        .fold("shelf_read", "bots", "Read helpers' saved replies, newest first; sort:oldest_unread selects unread oldest first; page with offset or cursor; "
              + "an id naming an agent contact reads its conversation", read: true),
        .fold("shelf_entry", "bots", "Read one helper reply; mark_read:false leaves it unread",
              ways: [.init("exact", ["id"]), .init("latest", ["bot_id"])]),
        .fold("bot_ask", "bots"),
        .fold("bot_run_once", "bots", "Run a helper once, by id; its outcome and bot.reply reference return to the asking conversation"),
        .fold("bot_create", "bots"),
        .fold("bot_update", "bots"),
        .fold("bot_learn", "bots", "Keep a note in your own notebook while you work as a helper; it is in front of you every time you work"),
        .fold("bot_pause", "bots", "Pause or resume a helper; its scheduled/event work, by id; a manual helper has no schedule to pause"),
        .fold("bot_delete", "bots", "Delete a helper, by id; keep its conversation, replies and owned run settlement"),
        ]
    }
}
