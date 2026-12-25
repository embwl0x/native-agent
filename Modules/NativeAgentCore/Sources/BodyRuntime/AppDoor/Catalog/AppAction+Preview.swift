import PersistenceCore
// Blueprint: | `AppAction+Preview.swift` | Action-owned preview eligibility |

extension AppAction {
    func runsInPreview(args: [String: JSONValue]) -> Bool {
        guard !authored, readOnly(args: args) else { return false }
        switch id {
        case "agent.introspect", "agent.jobs", "app.anatomy", "artifact.find", "browser.status",
             "calendar.calendars", "calendar.free_busy", "calendar.upcoming", "capabilities.lookup",
             "chat.message", "chat.scratch_read", "chat.search", "contacts.search", "desk.read",
             "files.excerpt", "files.grep", "files.info", "files.list", "files.spotlight",
             "git.diff", "git.log", "git.status", "git.summary", "mac.activity",
             "mac.clipboard_read", "mac.system_info", "mac.volume", "maps.route", "maps.search",
             "memory.proposals", "mind.dream_diary", "mind.inner_state", "node.list", "persona.doc", "persona.read",
             "queue.list", "reminders.due_today", "reminders.lists", "reminders.query", "reminders.read",
             "result.page", "schedule.list", "studio.canon", "studio.consult_read", "studio.recall", "studio.shelf", "time.now",
             "trace.calls", "trace.receipts", "trace.recent", "trace.usage", "web.search", "ability.list", "ability.read",
             "chat.list", "claude.read", "claude.sessions", "claude.worklog", "codex.read", "codex.sessions", "find", "mac.apps", "make.read", "mind.body",
             "mind.misses", "mind.night", "photos.count", "photos.recent", "record.read", "sense.make",
             "sense.versions", "setting.get":
            return true
        default:
            return false
        }
    }
}
