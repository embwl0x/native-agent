import Foundation
// Blueprint: | `QuietToolPage.swift` | Shared page definitions and authored-page descriptions |

public struct QuietToolPage: Sendable, Equatable {
    public let id: String
    public let title: String
    public let summary: String
    public init(id: String, title: String, summary: String) {
        self.id = id; self.title = title; self.summary = summary
    }

    public static let all: [QuietToolPage] = [
        QuietToolPage(id: "chat", title: "Chat",
                  summary: """
                      Conversations, attachments, voice (saying words out loud), agent name and status. Background read: page:chat, item:<conversation id>, 8 messages (args \
                      {limit}: max 16). Resolve with chat.list; older history: chat.search {session_id, sort:newest, limit:12}, no query; follow \
                      next_call. chat.message expands clipped bodies. Screen controls are separate actions.
                      """),
        QuietToolPage(id: "today", title: "Today",
                  summary: "Today at a glance: notifications, approvals, proposals, recent work, and what is waiting."),
        QuietToolPage(id: "memories", title: "Memories",
                  summary: "Saved facts, the Work pane Screen preference I learned, memories waiting for review, and the knowledge graph."),
        QuietToolPage(id: "desk", title: "Desk",
                  summary: "Projects, dependencies, schedules, pursuits, progress and outcomes. MY QUEUE holds what I promised or still owe the user. List it with desk.read query \"my queue\"."),
        QuietToolPage(id: "make", title: "Make",
                  summary: "Every made thing, newest first; follow next_call for more. item:<ref> reads its versions. The user sees a piece beside chat, in the Work pane: pane.show {\"view\":\"make\",\"ref\":\"<ref>\"}."),
        QuietToolPage(id: "notifications", title: "Notifications",
                  summary: """
                      How I let the user know or reach them on the Mac or paired phone when something happens. The user sees what needs them on the \
                      Inbox (Notifications in the rail) and sets notifications on Settings.
                      """),
        QuietToolPage(id: "bots", title: "Helpers",
                  summary: "The standing helper bots, their jobs, schedules and latest replies."),
        QuietToolPage(id: "personality", title: "Personality",
                  summary: "Identity, expression, about-you, growth and working-guideline documents, minds and dreams, and Studio, the creative notebook and journal."),
        QuietToolPage(id: "providers", title: "Providers",
                  summary: "AI accounts, usage, credits, resets and models by activity."),
        QuietToolPage(id: "trust", title: "Trust",
                  summary: "What I can do on this Mac, what I'm allowed to do, and what still needs the user. See Full Mac, permissions, approvals, macOS grants and activity capture. item:copies shows every copy of me, where it stands and what it holds."),
        QuietToolPage(id: "connectors", title: "Connectors",
                  summary: "What's connected: service connections and their saved keys (item:secrets), Telegram, the paired iPhone and its senses, and agent contacts."),
        QuietToolPage(id: "telegram", title: "Telegram",
                  summary: """
                      Telegram's actions: a test reply, clearing its logs, repairing its admission index, removing the token. The user sees and \
                      sets Telegram on Connectors.
                      """),
        QuietToolPage(id: "pairing", title: "iPhone pairing",
                  summary: """
                      Read home first for the iPhone's last-reported senses and their ages. The pairing page can remove a phone or ask for its fresh location. \
                      item:phone-senses reads each phone sense's setup, \
                      missing steps and the Phone senses guide. The user sees pairing, the phone's notifications and its senses on Connectors.
                      """),
        QuietToolPage(id: "agents", title: "Agents",
                  summary: """
                      Agent contacts and coding helpers: message, read, connect, stop, recipes, bridge jobs, and Claude's worklog of what Claude has \
                      been doing and working on, newest first. The user sees agent contacts on Connectors.
                      """),
        QuietToolPage(id: "mail", title: "Mail",
                  summary: "Apple Mail (every account added to Mail, Gmail included): read, search, triage, send and reply."),
        QuietToolPage(id: "calendar", title: "Calendar",
                  summary: "Which calendars you can see, upcoming events, free/busy, and calendar changes."),
        QuietToolPage(id: "reminders", title: "Reminders",
                  summary: "Reminders: due today, search, read, create, update, complete and delete."),
        QuietToolPage(id: "notes", title: "Notes", summary: "Apple Notes: search, create and update."),
        QuietToolPage(id: "contacts", title: "Contacts",
                  summary: "Contacts: search, create or update, and delete."),
        QuietToolPage(id: "messages", title: "Messages", summary: "Text messages (iMessage and SMS): unread texts and counts, recent conversations, and send."),
        QuietToolPage(id: "slack", title: "Slack", summary: "Slack's connection and the model the agent answers Slack with."),
        QuietToolPage(id: "files", title: "Files",
                  summary: "Read, list, search, excerpt and write files; apply a patch; Spotlight."),
        QuietToolPage(id: "shell", title: "Shell",
                  summary: "Shell commands, git, Swift builds and tests, remote nodes, and restarting or installing the app."),
        QuietToolPage(id: "web", title: "Web",
                  summary: "Read a public page privately, and search the web."),
        QuietToolPage(id: "browser", title: "Browser",
                  summary: "My own built-in browser window (show it on screen) and my own Chrome tab: open, read, links, screenshots, clicks and forms."),
        QuietToolPage(id: "mac", title: "Mac",
                  summary: """
                      The live screen: look, act by name, go to an app, file or URL, wait, read a document, menus, the clipboard, system info and app \
                      activity.
                      """),
        QuietToolPage(id: "music", title: "Music",
                  summary: "Apple Music: what's playing, play, pause or skip, search the library, tracks and playlists."),
        QuietToolPage(id: "capabilities", title: "Capabilities",
                  summary: """
                      What the agent can do and has learned to do: the abilities it made, by what they are for, its helpers and senses, and what it \
                      was built with.
                      """),
        QuietToolPage(id: "diagnostics", title: "Diagnostics",
                  summary: "Doctor's latest check and what it found, Status, Runs log, Cognition (my current thoughts; page.show {\"page\":\"cognition\"} puts them on screen) and Inspector."),
        QuietToolPage(id: "dreams", title: "Dreams", summary: "Dream diary entries, held reading and the user's cycle controls."),
        QuietToolPage(id: "knowledge", title: "Knowledge Graph", summary: "Entities, relationships and reviewed graph upkeep."),
        QuietToolPage(id: "cognition", title: "Cognition", summary: "The resident mind's reading, evidence and the user's controls."),
        QuietToolPage(id: "memory-upkeep", title: "Memory upkeep", summary: "Memory diagnostics and the user's upkeep controls."),
        QuietToolPage(id: "tools", title: "Tools",
                  summary: "Reusable abilities the agent makes and runs on demand: make, read, save, keep and manage them. The user sees them on Capabilities."),
        QuietToolPage(id: "settings", title: "Settings",
                  summary: """
                      Appearance, shortcuts, updates, the switches for an inner life, dreams and memory, notifications, and the search server.
                      """),
    ]


    public static let inbox = QuietToolPage(
        id: "inbox", title: "Inbox", summary: "Approval cards and notes by id and state. Read details and answers with page:inbox, item:<note or approval id>.")
    public static let unindexed = [
        QuietToolPage(id: "context", title: "Context", summary: ""),
        QuietToolPage(id: "agent_view", title: "Agent view", summary: ""),
    ]
    public static let simpleSettings = "simple_settings_menu"
    public static let drawOnly: [QuietToolPage] = [
        QuietToolPage(id: "home", title: "Home",
                      summary: "Home (app {} and the Agent view): notable today, what changed, what waits, my queue, working, people, helpers and places."),
        QuietToolPage(id: "simple", title: "Simple view",
                      summary: "The Simple shell on Chat: my card, the places, the folded Agents and Helpers lists, and the chat."),
        QuietToolPage(id: simpleSettings, title: "Simple view settings",
                      summary: "The Simple shell on Control's Settings tab, where Simple's settings live."),
    ]

    public static var ids: [String] { all.map(\.id) }

    public static func title(of key: String) -> String {
        page(named: key)?.title ?? key.prefix(1).uppercased() + key.dropFirst()
    }

    public static func page(named raw: String) -> QuietToolPage? {
        let key = AppDoorNames.resolve(raw)
        return all.first { $0.id == key }
    }

    public static func descriptions(_ catalog: PartFaceCatalog, ids: Set<String>,
                                    snapshot: (String) -> PartFaceSnapshot?) -> [QuietToolPage] {
        catalog.claims.filter { ids.contains($0.key) }.sorted { $0.key < $1.key }.map { id, claim in
            let title = snapshot(id)?.face?.title.flatMap { $0.isEmpty ? nil : $0 } ?? id
            let summary: String
            if let failure = catalog.failure { summary = failure.message } else {
                switch claim {
                case .success(let part): summary = "A page of the agent's own, drawn by its part \(part) from that part's notebook."
                case .failure(let failure): summary = failure.message
                }
            }
            return QuietToolPage(id: id, title: title, summary: summary)
        }
    }
}
