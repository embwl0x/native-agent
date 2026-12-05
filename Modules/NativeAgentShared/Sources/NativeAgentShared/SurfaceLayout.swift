// Blueprint: | `SurfaceLayout.swift` | Saved layout vocabulary, seed and projection to surfaces |

public struct SurfaceLayout: Codable, Sendable, Equatable {
    public struct Block: Codable, Sendable, Equatable {
        public var name: String
        public var hidden: Bool
        public var expanded: Bool?

        public init(name: String, hidden: Bool = false, expanded: Bool? = nil) {
            self.name = name; self.hidden = hidden; self.expanded = expanded
        }
    }

    public struct Profile: Codable, Sendable, Equatable {
        public var hidden: [String]
    }

    /// 1 as seeded; each write bumps it. A hand edit bumps nothing.
    public var layoutVersion: Int
    public var seededFrom: String
    public var updatedAt: String
    public var source: String
    /// The layout's digest as this app last wrote it; a hand edit leaves it behind.
    public var digest: String
    public var surfaces: [String: [Block]]
    public var profiles: [String: Profile]
    public var phone: String

    public static let path = "ui/layout.json"

    public static let placeRows: [[String]] = [
        ["mail", "calendar", "desk", "files", "browser"],
        ["memory", "skills", "research", "messages", "reminders", "today", "replies", "create", "connections", "crews", "delegations", "code"],
        ["notes", "contacts", "music", "slack", "notify", "status", "activity", "app"],
    ]

    /// Every surface, what it is, and its blocks in seed order with what each shows (empty when the name says it). The seed and the vocabulary: a name not
    /// here is refused, and one a newer build adds is placed at its seed position in a layout that lacks it.
    public static let vocabulary: [(surface: String, about: String, blocks: [(name: String, shows: String)])] = [
        ("home", "Home (app {} and the Agent view), top to bottom; people and helpers are also the Simple sidebar's Agents and Helpers, in this order", [
            ("notable", "NOTABLE TODAY"), ("changed", "CHANGED since the agent last looked"), ("waits", "what waits on the user"),
            ("queue", "MY QUEUE"), ("working", "WORKING: the agent's jobs and lines at work"),
            ("people", "PEOPLE: the agents in conversation with this agent"), ("helpers", "HELPERS"), ("senses", "MY SENSES"),
            ("elsewhere", "ELSEWHERE"), ("places", "PLACES, in the places order"), ("mac", "MAC"),
        ]),
        ("places", "Home's PLACES rows and the Agent view's rooms; a hidden place that names a page also leaves app {}'s page index",
            placeRows.joined().map { ($0, "") }),
        ("rail", "Advanced's rail, top to bottom, the last shown at its foot; a hidden page also leaves app {}'s page index", [
            ("chat", ""), ("today", ""), ("memories", ""), ("desk", ""), ("notifications", ""), ("bots", "Helpers"),
            ("divider", "the line between the rail's two groups"), ("personality", ""), ("providers", ""), ("trust", ""),
            ("connectors", ""), ("capabilities", ""), ("diagnostics", ""), ("settings", ""),
        ]),
        ("chat", "The chat's conversations column, top to bottom (Simple's profile hides it); expanded is whether a fold starts open", [
            ("rows", "the conversations"), ("briefs", "Briefs (folds)"), ("working", "Working: bridge and agent sessions (folds)"),
        ]),
        ("tabs.memories", "Memories' tabs, left to right", [("memories", ""), ("knowledge", "Knowledge graph")]),
        ("tabs.personality", "Personality's tabs, left to right", [("personality", ""), ("dreams", "")]),
        ("tabs.diagnostics", "Diagnostics' tabs, left to right", [
            ("diagnostics", "Health checks, status and runs"), ("Cognition", ""), ("Inspector", "Chat turn details"),
        ]),
        ("more", "The iPhone's More page, top to bottom", [("rooms", "Rooms"), ("setup", "Setup"), ("power", "Power user")]),
    ]

    public static let folds: Set<String> = ["chat.briefs", "chat.working"]

    public static let pageSurfaces: Set<String> = ["rail", "more"]
    public static let pagePrefix = "page:"
    public static let pageBlockAbout = """
        page:<id> places a page of the agent's own here: an active part whose face is {projection:true, page:"<id>"}, drawn from its \
        host.state notebook. Only a page of the agent's own now can be placed; a placed page that is not published draws nothing.
        """

    /// The page of the agent's own a `page:<id>` block places on `surface`, when the surface takes one and the id is one such a page may
    /// have. Whether that page exists now is the engine's to say.
    public static func ownPage(_ surface: String, _ block: String) -> String? {
        guard pageSurfaces.contains(surface), block.hasPrefix(pagePrefix) else { return nil }
        let page = String(block.dropFirst(pagePrefix.count))
        return AppDoorNames.ownPageRefusal(page) == nil ? page : nil
    }

    public static func placesOwnPage(_ key: String) -> Bool {
        pageSurfaces.contains { key.hasPrefix($0 + ".") && ownPage($0, String(key.dropFirst($0.count + 1))) != nil }
    }

    public static let profilesAbout = """
        simple, advanced and agent are the window's views (settings.view_mode shows one); each hides surface.block names in that view only. phone is \
        the profile the iPhone shows.
        """

    public static let shippedProfiles: [String: Profile] = [
        "simple": Profile(hidden: ["chat.rows", "chat.briefs", "chat.working"]),
        "advanced": Profile(hidden: []), "agent": Profile(hidden: []),
    ]

    public static func seed(from build: String, at: String, hidden: Set<String> = []) -> SurfaceLayout {
        var surfaces: [String: [Block]] = [:]
        for (surface, _, blocks) in vocabulary {
            surfaces[surface] = blocks.map { block in
                let key = surface + "." + block.name
                return Block(name: block.name, hidden: hidden.contains(key), expanded: folds.contains(key) ? false : nil)
            }
        }
        return SurfaceLayout(layoutVersion: 1, seededFrom: build, updatedAt: at, source: "seed", digest: "", surfaces: surfaces,
                             profiles: shippedProfiles,
                             phone: "simple")
    }

    /// A surface, profile or block a newer build added, at its seed position: after the nearest block that comes before it in the seed.
    /// A saved layout reads in the current vocabulary: a surface or block the vocabulary no longer has leaves, and what the user chose
    /// about every other block stands. A `page:<id>` block stays where its surface takes one and its id is one a page of the agent's own may have.
    public mutating func dropRemoved() {
        let known = Dictionary(uniqueKeysWithValues: Self.vocabulary.map { ($0.surface, Set($0.blocks.map(\.name))) })
        surfaces = Dictionary(uniqueKeysWithValues: surfaces.compactMap { surface, blocks in
            known[surface].map { names in (surface, blocks.filter { names.contains($0.name) || Self.ownPage(surface, $0.name) != nil }) }
        })
        let named = Set(known.flatMap { surface, names in names.map { surface + "." + $0 } })
        for name in profiles.keys { profiles[name]?.hidden.removeAll { !named.contains($0) && !Self.placesOwnPage($0) } }
    }

    public mutating func addMissing() {
        let fresh = Self.seed(from: seededFrom, at: updatedAt)
        for (surface, seeded) in fresh.surfaces {
            var blocks = surfaces[surface] ?? []
            for (index, block) in seeded.enumerated() where !blocks.contains(where: { $0.name == block.name }) {
                let after = seeded[..<index].reversed().lazy.compactMap { prior in blocks.firstIndex { $0.name == prior.name } }.first
                blocks.insert(block, at: after.map { $0 + 1 } ?? 0)
            }
            surfaces[surface] = blocks
        }
        for (name, profile) in fresh.profiles where profiles[name] == nil { profiles[name] = profile }
    }

    public func shown(_ surface: String, profile: String?) -> [Block] {
        let off = Set(profile.flatMap { profiles[$0]?.hidden } ?? [])
        return (surfaces[surface] ?? []).filter { !$0.hidden && !off.contains(surface + "." + $0.name) }
    }

    public func arranged<Item>(_ surface: String, profile: String?, _ items: [Item], name: (Item) -> String) -> [Item] {
        shown(surface, profile: profile).compactMap { block in items.first { name($0) == block.name } }
    }

    public func isShown(_ surface: String, _ name: String, profile: String?) -> Bool {
        shown(surface, profile: profile).contains { $0.name == name }
    }

    public func expanded(_ surface: String, _ name: String) -> Bool {
        surfaces[surface]?.first { $0.name == name }?.expanded ?? false
    }
}
