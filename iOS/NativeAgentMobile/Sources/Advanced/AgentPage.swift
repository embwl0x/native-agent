import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentPage.swift` | The agent as one page: who they are, what they may reach and do, the pages they made and the tools that show how they work, laid out as the Mac's layout asks when it has one |

struct AgentPage: View {
    struct Place: Identifiable {
        let id: String
        let title: String
        var detail: String?
        let thing: PhoneThing
    }

    @Environment(PairedMacClient.self) private var bridgeClient
    @Environment(\.faceRouter) private var router
    @State private var pushed: MobileFaceDestination?
    @State private var repairs = false
    private let sync = iCloudSyncEngine.shared

    static var places: [Place] { rooms + setup + power + own([]) }

    private static func page(_ id: String, _ title: String, _ detail: String? = nil) -> Place {
        Place(id: id, title: title, detail: detail, thing: PhoneThing(.page(.page(id))))
    }

    private static var rooms: [Place] {
        [page("home", "Home", "What I'm doing and what waits on you"), page("memories", "Memories", "What I remember"),
         page("personality", "Personality", "How I think and sound"), page("dreams", "Dreams"),
         page("capabilities", "Capabilities", "What I can do, and what's installed"), page("bots", "Helpers", "Run and manage helpers"),
         page("connectors", "Connectors", "The services I can reach"), page("trust", "Trust", "What I may do on my own")]
    }

    private static var setup: [Place] {
        [page("providers", "Providers", "The models I think with"),
         Place(id: "settings", title: "Settings", detail: "This \(PhoneDevice.name), its link to your Mac, and the Mac's own settings",
               thing: PhoneThing(.settings(connection: false)))]
    }

    private static var power: [Place] {
        PhoneTool.allCases.map { Place(id: PhoneReach.localPage + "/" + $0.rawValue, title: $0.title, thing: PhoneThing(.tool($0))) }
    }

    private static func own(_ placed: Set<String>) -> [Place] {
        iCloudSyncEngine.shared.faces.keys.sorted().compactMap { id in
            guard !placed.contains(id), AppDoorNames.ownPageRefusal(id) == nil else { return nil }
            return ownPage(id)
        }
    }

    private static func ownPage(_ id: String) -> Place? {
        guard let face = iCloudSyncEngine.shared.faces[id]?.face else { return nil }
        return page(id, face.title.trimmedNonEmpty ?? id, face.line)
    }

    var body: some View {
        AlivePage(title: sync.displayName(fallback: "Agent")) {
            FaceView(face: face, door: door, session: sync.pageSessions.page("phone-agent"))
        }
        .navigationDestination(item: $pushed) { $0.view }
        .refreshable {
            await sync.refreshLightweightSnapshots()
            await sync.refreshPages()
            await sync.refreshSnapshotGroup(.advanced)
        }
        .sheet(isPresented: $repairs) {
            PairingView(onSkip: { repairs = false }, onPaired: { repairs = false })
        }
        #if DEBUG
        .onAppear {
            switch MobileDesignSamples.screen {
            case "settings": PhoneRoom.shared.open(PhoneThing(.settings(connection: false)))
            case "mac-tools": PhoneRoom.shared.open(PhoneThing(.tool(.tools)))
            case "status": PhoneRoom.shared.open(PhoneThing(.tool(.diagnostics)))
            case "pairing": repairs = true
            case .some(let page):
                if let tool = PhoneTool(rawValue: page) { PhoneRoom.shared.open(PhoneThing(.tool(tool))) } else { pushed = .page(page) }
            case .none: break
            }
        }
        #endif
    }

    private func rows(_ places: [Place]) -> [PartFace.Row] {
        places.map { .init(id: $0.id, title: $0.title, detail: $0.detail, open: "page:" + $0.id) }
    }

    private var face: PartFace {
        var sections: [PartFace.Section] = []
        if bridgeClient.pairingStore?.isPaired == true, let wait = bridgeClient.interruption {
            sections.append(.init(id: "connection", rows: [
                .init(id: "wait", title: wait.line, tone: .attention,
                      actions: wait.update.map { [.init(id: "mac-update", label: MacWait.updateTitle, open: "url:" + $0.absoluteString)] })
            ]))
        } else if !bridgeClient.connection.holds {
            sections.append(.init(id: "connection", rows: [
                .init(id: "pair", title: bridgeClient.line, detail: bridgeClient.connection.headline.lever,
                      actions: [.init(id: "pair", label: "Pair with Mac", call: .init("phone.pair"))])
            ]))
        }
        let blocks = sync.surfaceLayout?.value.map { layout in layout.shown("more", profile: layout.phone).map(\.name) } ?? ["rooms", "setup", "power"]
        var placed: Set<String> = []
        for block in blocks {
            switch block {
            case "rooms": sections.append(.init(id: block, rows: rows(Self.rooms)))
            case "setup": sections.append(.init(id: block, title: "Setup", rows: rows(Self.setup)))
            case "power": sections.append(.init(id: block, title: "How I work",
                                                footer: "These read from your Mac, so it has to be within reach.", rows: rows(Self.power)))
            default:
                guard let page = SurfaceLayout.ownPage("more", block), let own = Self.ownPage(page) else { continue }
                placed.insert(page)
                sections.append(.init(id: block, rows: rows([own])))
            }
        }
        let own = Self.own(placed)
        if !own.isEmpty { sections.append(.init(id: "own", title: "Pages I made", rows: rows(own))) }
        return .init(sections: sections)
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { link in
            if case .page(let page, nil)? = FaceLink(link), page != "settings" { pushed = .page(page) }
            else { router.open(link) { pushed = $0 } }
        }) { submission in
            guard !submission.checking, submission.expectedCall.action == "phone.pair" else { return .init(effects: .unknown) }
            repairs = true
            return .init(effects: .none, accepted: true)
        }
    }
}
