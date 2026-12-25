import BodyRuntime
import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CommandPaletteInventory.swift` | Everything the palette can jump to, in the order equal matches keep: pages, place names, tabs, own pages, settings, Desk items, dreams, helper replies, memories, actions, conversations |

enum CommandPaletteInventory {
    @MainActor
    static func places(layout: SurfaceLayoutAvailability, agentName: String, ownPages: [QuietToolPage]) -> [PaletteCandidate] {
        let rail = SidebarItem.rail(layout).compactMap { $0 }
        let first = Set(rail.prefix(8))
        let pages = (rail + SidebarItem.allCases.filter {
            !rail.contains($0) && SidebarItem.shellHome(for: $0) == nil && SidebarItem.doorPage($0) != nil
        }).map { candidate("tab.\($0.rawValue)", $0.shellRailTitle, .page($0.rawValue), "Page", shownFirst: first.contains($0)) }
        let placedNames = ShellSurface.allCases.flatMap { surface -> [PaletteCandidate] in
            let item = surface.firstPage
            let title = surface.title(agentName: "", simple: true)
            var names = title == item.shellRailTitle ? [] : [title]
            if surface == .agent {
                let named = surface.title(agentName: agentName)
                if named != title, ShellSurface.named(named, agentName: agentName) == .agent { names.append(named) }
            }
            return names.enumerated().map { candidate("place.\(surface.rawValue).\($0)", $1, .page(item.rawValue), "Page") }
        }
        let tabs = ShellRailTab.all(layout, includeHidden: true).flatMap { page, tabs in
            tabs.filter { $0.title != page.shellRailTitle }.map { tab in
                candidate("railtab.\(page.rawValue).\(tab.key)", tab.title, .tab(page: page.rawValue, tab: tab.key), "Tab",
                          detail: page.shellRailTitle, words: tab.key)
            }
        }
        let authored = ownPages.map {
            candidate(SurfaceLayout.pagePrefix + $0.id, $0.title, .page(SurfaceLayout.pagePrefix + $0.id), "Page", words: $0.id)
        }
        return pages + placedNames + tabs + authored
    }

    static let actions = [
        candidate("action.new_chat", "New chat session", .newConversation, "Action", detail: "Start a fresh chat"),
        candidate("action.refresh_activity", "Refresh Today", .refresh(.panel(SidebarItem.activity.rawValue)), "Action",
                  detail: "Reload approvals, Inbox, and proposals"),
        candidate("action.reload_all", "Refresh everything", .refresh(.all), "Action", detail: "Read every page again"),
    ]

    static func deskItems(_ items: [DeskItem], active: Set<String>) -> [PaletteCandidate] {
        items.sorted { $0.updatedAt > $1.updatedAt }.map { item in
            let version = active.contains(item.handle) ? item.updatedAt : nil
            let summary = TodayWords.line(item.summary ?? "", limit: 90)
            let detail = [item.alias, item.project, summary].filter { !$0.isEmpty }.joined(separator: " · ")
            let words = [item.alias, item.title, item.project, summary].joined(separator: " ")
            return candidate("desk.\(item.handle)", TodayWords.line(item.title, limit: 90), .desk(item.handle, updatedAt: version),
                             item.status.isTerminal ? "Desk · Done" : "Desk", detail: TodayWords.line(detail, limit: 90),
                             words: NativeAppSecretRedactor.redactText(words))
        }
    }

    static func dreams(_ entries: [DreamEntry]) -> [PaletteCandidate] {
        entries.prefix(40).map { entry in
            let excerpt = firstLine(entry.content ?? "")
            return candidate("dream.\(entry.date)", excerpt.isEmpty ? "Dream · \(entry.date)" : excerpt, .dream(entry.date), "Dream",
                             detail: "Dream · \(entry.date)")
        }
    }

    static func botReplies(_ replies: [(BotsShelfRecord, ShelfEntry)]) -> [PaletteCandidate] {
        replies.map { record, entry in
            candidate("bot.\(entry.id.uuidString)",
                      entry.headline.isEmpty ? firstLine(entry.actualReply) : TodayWords.line(entry.headline, limit: 90),
                      .helperResult(bot: record.id, entry: entry.id), "Helper",
                      detail: "\(record.definition.name) · \(BotsShelfRecord.shortDate(entry.runAt))")
        }
    }

    static func memories(_ memories: [MindCore.MemoryRecord]) -> [PaletteCandidate] {
        memories.sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }.map { record in
            candidate("memory.\(record.id)", firstLine(record.text), .memory(record.id), "Memory",
                      detail: record.layer.flatMap { $0.isEmpty ? nil : "Memory · \($0)" } ?? "Memory")
        }
    }

    static func conversations(_ sessions: [NativeAgentShared.ChatSession]) -> [PaletteCandidate] {
        sessions.filter { $0.archived != true }.sorted {
            let lhs = $0.updatedAt ?? $0.createdAt, rhs = $1.updatedAt ?? $1.createdAt
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }.map { conversation($0, detail: ChatShellConversationRow.preview(for: $0)) }
    }

    static func conversation(_ session: NativeAgentShared.ChatSession, detail: String) -> PaletteCandidate {
        candidate("chat.\(session.id)", ChatShellConversationRow.faceTitle(session.displayTitle),
                  .conversation(session.id), "Chat", detail: detail)
    }

    static func passage(_ hit: ChatHistoryIndex.PaletteHit, title: String?) -> PaletteCandidate {
        let session = hit.sessionID, message = hit.messageID
        let target: FacePaletteTarget = hit.archive.map { .archived($0) } ?? .conversation(session, message: message)
        let label = ChatShellConversationRow.faceTitle(title ?? "Saved conversation")
        return candidate("passage.\(session.utf8.count).\(session).\(message)", label, target, hit.archive != nil ? "Archive" : "Message",
                         detail: String(hit.date.prefix(10)) + " · " + hit.snippet)
    }

    static func candidate(_ id: String, _ title: String, _ target: FacePaletteTarget, _ kind: String, detail: String? = nil,
                          words: String? = nil, shownFirst: Bool = false) -> PaletteCandidate {
        let detail = detail.flatMap { $0.isEmpty ? nil : NativeAppSecretRedactor.redactText($0) }
        return PaletteCandidate(row: .init(id: id, title: NativeAppSecretRedactor.redactText(title), detail: detail, value: kind, actions: []), target: target,
                                words: words, shownFirst: shownFirst)
    }

    private static func firstLine(_ text: String, limit: Int = 90) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" } ?? ""
        return TodayWords.line(line, limit: limit)
    }
}
