import SwiftUI
import NativeAgentShared

// Blueprint: | `ShellSurface.swift` | Mac place layout and last tab; the pages a place shows as tabs, none when it has one page (`tabs`), and `ShellSurfaceTabs`, those tabs, named by their place to accessibility, over the page in a window and as the bar of a HUD pane |

extension ShellSurface {
    static func shown(_ layout: SurfaceLayoutAvailability, profile: String) -> [ShellSurfacePages] {
        let rows = SidebarItem.railRows(layout, profile: profile)
        return allCases.compactMap { surface in
            let pages = surface.pages(rows)
            return pages.isEmpty ? nil : ShellSurfacePages(surface: surface, pages: pages)
        }
    }

    func pages(_ rows: [ShellRailRow]) -> [ShellRailRow] {
        rows.filter { $0.surface == self }
    }

    @MainActor func tabs(_ appModel: AppModel, profile: String) -> [ShellRailRow] {
        guard let layout = appModel.shellLayout else { return [] }
        let pages = pages(SidebarItem.railRows(layout, profile: profile))
        return pages.count > 1 ? pages : []
    }

    func opening(_ pages: [ShellRailRow], last: ShellRailRow?) -> ShellRailRow? {
        if let last, pages.contains(last) { return last }
        if pages.contains(.item(firstPage)) { return .item(firstPage) }
        return pages.first
    }

    @MainActor static func named(_ word: String, appModel: AppModel) -> ShellSurface? {
        named(word, agentName: appModel.agentDisplayName)
    }
}

struct ShellSurfacePages: Identifiable {
    let surface: ShellSurface
    let pages: [ShellRailRow]
    var id: ShellSurface { surface }
}

extension ShellRailRow {
    var doorPage: String? {
        switch self {
        case .item(let item): SidebarItem.doorPage(item)
        case .page(let page): page
        case .divider: nil
        }
    }

    var surface: ShellSurface? {
        switch self {
        case .item(let item): ShellSurface(item)
        case .page: .agent
        case .divider: nil
        }
    }

    var identifier: String? {
        switch self {
        case .item(let item): "sidebar.item.\(item.rawValue)"
        case .page(let page): "sidebar.page.\(page)"
        case .divider: nil
        }
    }
}

@MainActor struct ShellPageWords {
    private let titles: [String: String]
    private let catalog: PartFaceCatalog?

    init(_ appModel: AppModel, pages: [ShellRailRow]) {
        var hasOwnPage = false
        titles = Dictionary(uniqueKeysWithValues: pages.compactMap { row -> (String, String)? in
            guard case .page(let id) = row else { return nil }
            hasOwnPage = true
            guard let title = appModel.face.slot(.pageTitle(id)).value(as: PageTitleFace.self)?.title,
                  !title.isEmpty else { return nil }
            return (id, title)
        })
        catalog = hasOwnPage ? appModel.face.slot(PageFaceKey.catalog).value(as: PartFaceCatalog.self) : nil
    }

    func title(_ row: ShellRailRow) -> String {
        switch row {
        case .item(let item): return item.shellRailTitle
        case .page(let page):
            if catalog?.claims[page] != nil { return titles[page] ?? page }
            if catalog?.failure != nil { return "\(page) · unavailable" }
            if catalog == nil { return "\(page) · waiting" }
            return "\(page) · unclaimed"
        case .divider: return ""
        }
    }
}

struct ShellPageWordObservation: ViewModifier {
    let pages: [ShellRailRow]
    func body(content: Content) -> some View {
        content.background {
            ForEach(pages.compactMap { row -> String? in if case .page(let id) = row { id } else { nil } }, id: \.self) { id in
                Color.clear.frame(width: 0, height: 0)
                    .modifier(FaceObservation(demand: .key(.pageTitle(id))))
            }
        }
    }
}

struct ShellSurfaceTabs: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.shellReach) private var reach
    @Environment(\.layoutProfile) private var layoutProfile
    let surface: ShellSurface
    let pages: [ShellRailRow]
    let shown: ShellRailRow
    let select: (ShellRailRow) -> Void

    var body: some View {
        let words = ShellPageWords(appModel, pages: pages)
        let waiting = pages.contains(.item(.activity)) && appModel.waitingOnPerson == true
        ShellTabs(tabs: pages.map { page in
            ShellTab(key: page, title: words.title(page), identifier: page.identifier, needsYou: waiting && page == .item(.activity))
        }, selection: Binding(get: { shown }, set: { select($0) }),
           label: surface.title(agentName: appModel.agentDisplayName, simple: layoutProfile == SimpleViewMode.simple),
           reach: { reach?.toward($0, near: $1, from: "tab." + String(describing: $0)) })
            .id(surface)
            .transition(.identity)
            .modifier(ShellPageWordObservation(pages: pages))
    }
}
