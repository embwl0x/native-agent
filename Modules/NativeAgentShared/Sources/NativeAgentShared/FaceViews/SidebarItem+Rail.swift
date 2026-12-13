// Blueprint: | `SidebarItem+Rail.swift` | Ordered rail rows and app items from a surface layout |

extension SidebarItem {
    public static func railRows(_ names: [String], itemForName: (String) -> SidebarItem?) -> [ShellRailRow] {
        names.map { name in
            if let page = SurfaceLayout.ownPage("rail", name) { return .page(page) }
            return itemForName(name).map(ShellRailRow.item) ?? .divider
        }
    }

    public static func rail(_ rows: [ShellRailRow]) -> [SidebarItem?] {
        rows.flatMap { row -> [SidebarItem?] in
            switch row {
            case .item(let item): [item]
            case .divider: [nil]
            case .page: []
            }
        }
    }
}
