import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+HomeGroup.swift` | Home action declarations |

extension AppActions {
    static func homeGroup() -> [AppAction] {
        [
        AppAction("find", "*", "Discover actions and pages by intent", [.required("what|query")],
                  answers: FindAnswer.self,
                  warn: "The same discovery as app {find:\"words\"}. Pass what or query inside args.",
                  tool: "app_find", read: true),
        AppAction("photos.count", "files", "Count pictures and videos in Photos by date and type",
                  [.optional("start", .dateTime), .optional("end", .dateTime), .optional("media_type")],
                  answers: PhotosAnswer.self,
                  warn: """
                      start/end: local date words or ISO 8601 with timezone, start inclusive/end exclusive. media_type: all (default), image (photo or photos), or video (videos). Missing macOS Photos \
                      access raises a permission card; only the user taps Allow. Limited access counts only shared assets.
                      """,
                  tool: "photos_read", input: verb("count"), read: true),
        AppAction("photos.recent", "files", """
            Read details of recent pictures and videos in Photos. Creation date, type, dimensions, favorite and location coordinates
            """,
                  [.optional("limit", .integer), .optional("offset", .integer), .optional("start", .dateTime), .optional("end", .dateTime), .optional("media_type")],
                  answers: PhotosAnswer.self,
                  warn: """
                      limit: 1–100, default 10, newest creation first; offset goes on from next_offset. start/end: local date words or ISO 8601 with timezone, start inclusive/end exclusive. media_type: all \
                      (default), image (photo or photos), or video (videos). Details only, no image content. Only the user can allow Photos access on the permission card.
                      """,
                  tool: "photos_read", input: verb("recent"), read: true),
        AppAction("inbox.archive", "inbox", "Archive an Inbox note", [.required("ids|id", .thing(InboxNote.self)), .required("reason")],
                  answers: InboxSettled.self, tool: "inbox", input: verb("archive")),
        AppAction("inbox.acknowledge", "inbox", "Archive an Inbox note", [.required("ids|id", .thing(InboxNote.self)), .required("reason")],
                  answers: InboxSettled.self, tool: "inbox", input: verb("archive")),
        AppAction("inbox.dismiss", "inbox", "Dismiss an Inbox note", [.required("ids|id", .thing(InboxNote.self)), .required("reason")],
                  answers: InboxSettled.self, tool: "inbox", input: verb("dismiss")),
        AppAction("inbox.mark_read", "inbox", "Mark an Inbox note read (opening a note does this)", [.required("ids|id", .thing(InboxNote.self)), .required("reason")],
                  answers: InboxSettled.self,
                  tool: "inbox", input: verb("mark_read")),
        AppAction("inbox.repair", "inbox", "Repair what an Inbox note is about", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], tool: "inbox", input: verb("repair")),
        AppAction("inbox.act", "inbox", "Do what an Inbox note offers", [.required("id", .thing(InboxNote.self)), .optional("action")],
                  answers: InboxActed.self, subject: ["id"], irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall],
                  tool: "inbox", input: verb("act")),
        AppAction("inbox.clean_up", "inbox", "Clean up the Inbox", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], tool: "inbox", input: press("act")),
        AppAction("inbox.open_approvals", "inbox", "Open the approvals", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], tool: "inbox", input: press("open_approvals")),
        AppAction("inbox.not_now", "inbox", "Say not now to an Inbox note", [.required("id", .thing(InboxNote.self)), .optional("reason")],
                  answers: InboxActed.self, subject: ["id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], warn: """
                      declines the card. The user's own Not now wakes the conversation that raised it; mine does not:\u{20}
                      """
                      + "the card retires and that request does not run again",
                  tool: "inbox", input: verb("not_now")),
        AppAction("inbox.withdraw", "inbox", "Take back a request I made; my own pending approval", [.required("id", .thing(InboxNote.self)), .optional("reason")],
                  answers: InboxActed.self, subject: ["id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "inbox", input: verb("withdraw")),
        AppAction("inbox.open_on_mac", "inbox", "Open an Inbox note on the Mac", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], owner: .person("it opens the card for the user at the Mac",
                  instead: "inbox.not_now declines it; inbox.archive retires a stale one", asks: false,
                      name: "Opening an approval on the Mac"), tool: "inbox", input: press("act")),
        AppAction("inbox.approve", "inbox", "Approve a request", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "inbox",
                  input: press(InboxActionVocabulary.ApprovalAction.approve.rawValue), scope: """
                  Approve this exact waiting card when the user tells you in their own Mac chat, paired-phone or allowlisted Telegram message. \
                  Read the Inbox card first: any other call in this turn requires a fresh message or their tap. \
                  A message joining a running turn needs a fresh message after that turn ends so the decision can name its authorizing message. \
                  Peer-steered turns, helpers and wakes cannot decide it; permanent deletion needs their tap
                  """),
        AppAction("inbox.deny", "inbox", "Deny a request", [.required("id", .thing(InboxNote.self))],
                  answers: InboxActed.self, subject: ["id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "inbox",
                  input: press(InboxActionVocabulary.ApprovalAction.reject.rawValue), scope: """
                  Deny this exact waiting card on the user's own authenticated message, under the same authority as inbox.approve
                  """),
        ]
    }
}
