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
        case .dream(let date): return .thing(PhoneThing(.page(.item(page: "dreams", item: date))))
        case .letter, .internetAccounts: return .onMac("This opens on your Mac.")
        case nil: return .onMac("This has nowhere to open on this \(PhoneDevice.name).")
        }
    }

    static func opens(_ link: String) -> Bool {
        if case .onMac = place(link) { return false }
        return true
    }

    private static func page(_ page: String, item: String?, link: String) -> Place {
        let sync = iCloudSyncEngine.shared
        let name = item.map { page + "/" + $0 } ?? page
        let alias = item == nil ? nil : AppDoorNames.aliases[name.lowercased()]
        if alias == "cognition" { return .thing(PhoneThing(.page(.item(page: "cognition", item: "proposals")))) }
        let page = alias ?? page
        let item = alias == nil ? item : nil
        func show(_ destination: MobileFaceDestination) -> Place { .thing(PhoneThing(.page(destination))) }
        switch (page, item) {
        case (localPage, let item?):
            return PhoneTool(rawValue: item).map { .thing(PhoneThing(.tool($0))) } ?? .thing(PhoneThing(.settings(connection: false)))
        case ("desk", nil), ("table", nil): return .thing(PhoneThing(.table(nil)))
        case ("desk", let item?): return show(.item(page: page, item: item))
        case ("knowledge", nil): return .thing(PhoneThing(.tool(.graph)))
        case ("personality", "dreams"): return show(.page("dreams"))
        case ("personality", "documents"): return .onMac("Read or edit on your Mac.")
        case ("dreams", let date?): return show(.item(page: page, item: date))
        case ("home", let id?) where id.hasPrefix("agent/") && !id.hasPrefix("agent/bot:"):
            return show(.agent(String(id.dropFirst("agent/".count))))
        case ("diagnostics", let id?) where sync.runs.contains(where: { $0.id == id }): return show(.run(id))
        case ("memories", let id?) where MemoriesFaceTarget(row: id)?.reads == true: return show(.document(page: page, item: id))
        case ("today", nil), ("activity", nil): return .thing(PhoneThing(.page(.page("today"))))
        case ("inbox", nil), ("approvals", nil): return .thing(PhoneThing(.page(.page("inbox"))))
        case ("memory_proposals", _), ("memory", nil): return .thing(PhoneThing(.page(.page("memories"))))
        case ("settings", nil), ("control", nil): return .thing(PhoneThing(.settings(connection: false)))
        case ("diagnostics", nil): return .thing(PhoneThing(.tool(.diagnostics)))
        case ("chat", nil): return .conversation(nil)
        default: break
        }
        if let snapshot = sync.faces[page] {
            guard let item else { return show(.page(page)) }
            let face = snapshot.face
            if face?.allRows.contains(where: { $0.id == item && $0.open != link }) == true { return show(.row(page: page, row: item)) }
            if ["capabilities", "connectors", "diagnostics"].contains(page)
                || (page == "bots" && DocumentSubject.helperRun(item) != nil)
                || face?.sections.contains(where: { $0.block?.kind == "document" && $0.block?.key == item }) == true {
                return show(.document(page: page, item: item))
            }
            if face?.sections.contains(where: { $0.id == item && $0.more?.read != nil }) == true
                || face?.allRows.contains(where: { $0.id == item && $0.read != nil }) == true
                || ["trust", "knowledge", "memory-upkeep", "cognition", "bots"].contains(page)
                || page == "memories" && item.hasPrefix("kept-")
                || page == "inbox" && (item == "earlier" || item.hasPrefix("earlier:")) {
                return show(.item(page: page, item: item))
            }
        }
        if item == nil, ShellSurface.named(page, agentName: sync.displayName(fallback: "Agent")) == .agent { return .thing(PhoneThing(.agent)) }
        return .onMac((sync.faces[page]?.face?.title ?? QuietToolPage.title(of: page)) + " opens on your Mac.")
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
        face.sections.removeAll { $0.block?.isMade == true && $0.block?.key == PageFaceKey.madeList }
        for index in face.sections.indices {
            if face.sections[index].id == "documents", face.sections[index].rows.contains(where: { $0.open == "page:personality/documents" }) {
                face.sections[index].footer = "Read or edit on your Mac."
            }
            face.sections[index].rows = face.sections[index].rows.map { $0.reachable }
        }
        return face
    }
}
