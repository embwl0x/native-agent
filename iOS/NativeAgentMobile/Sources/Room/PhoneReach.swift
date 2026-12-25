import Foundation
import NativeAgentShared
// Blueprint: | `PhoneReach.swift` | Where a link leads on this phone: a conversation, a request, a thing opened whole, a site, or only the Mac; a row whose link leads only to the Mac is drawn without it, so it does not look tappable |

@MainActor enum PhoneReach {
    enum Place {
        case conversation(NotifiedChat?)
        case asked(PhoneDestination)
        case thing(PhoneThing)
        case outside(URL)
        case onMac(String)
    }

    static let localPage = "phone.local"

    static func place(_ link: String) -> Place {
        switch FaceLink(link) {
        case .chat(let session): return .conversation(NotifiedChat(session: session))
        case .message(let message, let session): return .conversation(NotifiedChat(session: session, message: message))
        case .approval(let id): return .asked(PhoneDestination(.request(id)))
        case .card(let id): return .asked(PhoneDestination(.item(id)))
        case .url(let url): return .outside(url)
        case .page(let page, let item): return self.page(page, item: item, link: link)
        case .dream, .letter, .internetAccounts: return .onMac("This opens on your Mac.")
        case nil: return .onMac("This has nowhere to open on this iPhone.")
        }
    }

    static func opens(_ link: String) -> Bool {
        if case .onMac = place(link) { return false }
        return true
    }

    private static func page(_ page: String, item: String?, link: String) -> Place {
        let sync = iCloudSyncEngine.shared
        switch (page, item) {
        case (localPage, let item?):
            return PhoneTool(rawValue: item).map { .thing(PhoneThing(.tool($0))) } ?? .thing(PhoneThing(.settings(connection: false)))
        case ("desk", nil), ("table", nil): return .thing(PhoneThing(.table(nil)))
        case ("desk", let item?): return .thing(PhoneThing(.page(MobileFaceDestination(link) ?? .item(page: "desk", item: item))))
        case ("today", nil), ("activity", nil): return .thing(PhoneThing(.page(.page("today"))))
        case ("today", "inbox"), ("today", "approvals"), ("inbox", nil), ("approvals", nil): return .thing(PhoneThing(.page(.page("inbox"))))
        case ("memory_proposals", _), ("memory", nil): return .thing(PhoneThing(.page(.page("memories"))))
        case ("settings", nil), ("control", nil): return .thing(PhoneThing(.settings(connection: false)))
        case ("diagnostics", nil): return .thing(PhoneThing(.tool(.diagnostics)))
        case ("chat", nil): return .conversation(nil)
        default: break
        }
        if let destination = MobileFaceDestination(link) { return .thing(PhoneThing(.page(destination))) }
        if item == nil, ShellSurface.named(page, agentName: sync.displayName(fallback: "Agent")) == .agent { return .thing(PhoneThing(.agent)) }
        return .onMac((sync.faces[page]?.face?.title ?? QuietToolPage.page(named: page)?.title ?? page) + " opens on your Mac.")
    }
}

extension PartFace.Row {
    @MainActor var reachable: PartFace.Row {
        var row = self
        if let open, !PhoneReach.opens(open) { row.open = nil }
        row.actions = actions?.filter { action in action.call != nil || action.open.map { PhoneReach.opens($0) } ?? true }
        row.rows = rows?.map { $0.reachable }
        return row
    }
}

extension PartFace {
    @MainActor var reachable: PartFace {
        var face = self
        for index in face.sections.indices { face.sections[index].rows = face.sections[index].rows.map { $0.reachable } }
        return face
    }
}
