import Foundation
// Blueprint: | `AppDoorNames.swift` | Page and item aliases and authored-page identity |

/// The door's read names. Layout block ids remain storage keys, never aliases on disk.
public enum AppDoorNames {
    public static let partPages = ([QuietToolPage.inbox] + QuietToolPage.all + QuietToolPage.unindexed).map(\.id)
    public static let places = ["desk": "ongoing", "mac": "computer", "memories": "memory", "bots": "helpers", "notifications": "notify"]

    public static let aliases: [String: String] = [
        "approvals": "inbox", "approval": "inbox", "pending approvals": "inbox",
        "inbox policy": "notifications", "inbox_policy": "notifications", "proactive": "notifications",
        "memory": "memories", "moments": "memories", "provider": "providers", "models": "providers",
        "trust center": "trust", "trust_center": "trust", "permissions": "trust",
        "setup": "settings", "preferences": "settings", "iphone": "pairing", "phone": "pairing",
        "pair": "pairing", "pairing devices": "pairing", "iphone pairing": "pairing", "chrome": "browser",
        "phone senses": "pairing/phone-senses",
        "ongoing": "desk", "computer": "mac", "skill": "skills", "agent": "agents", "abilities": "tools", "ability": "tools",
        "bot": "bots", "helpers": "bots", "connector": "connectors",
        // Trust and Connectors both show secrets; the name alone opens their home, Connectors' Kept secrets.
        "secrets": "connectors/secrets",
        "skills & tools": "skills",
        "health": "status", "doctor": "diagnostics/doctor",
        "today/approvals": "inbox", "today/inbox": "inbox", "today/cognitionproposals": "cognition",
        "memories/graph": "knowledge", "memories/upkeep": "memory-upkeep",
    ]

    public static let homeItems: Set<String> = [
        "research", "replies", "create", "connections", "crews", "delegations", "code",
        "notify", "status", "activity",
    ]

    public static func resolve(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return aliases[key] ?? key
    }

    static let placeNames: Set<String> = homeItems.union(["home", "app", "current", "visible", "senses"])
        .union(SurfaceLayout.vocabulary.filter { $0.surface.hasPrefix("tabs.") }.flatMap { $0.blocks.map { $0.name.lowercased() } })

    public static func ownPageRefusal(_ page: String) -> String? {
        guard page.range(of: "^[a-z][a-z0-9-]{1,31}$", options: .regularExpression) != nil else {
            return "A page of the agent's own is 2 to 32 lowercase letters, digits or hyphens, starting with a letter."
        }
        guard !partPages.contains(page), aliases[page] == nil, !placeNames.contains(page) else {
            return "\(page) is already one of the app's pages, rooms or tabs; name a page of the agent's own."
        }
        return nil
    }

    public static func step(page: String, item: String, action: Bool) -> (page: String, item: String?, label: String)? {
        let requested = page.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = resolve(requested)
        let parts = canonical.split(separator: "/", maxSplits: 1).map(String.init)
        if !requested.isEmpty, let first = parts.first, requested != canonical || parts.count == 2 {
            // The page name normalizes; the item keeps its own text, so page:"chat/ABC123" reads ABC123 as item:"ABC123" does.
            let typedItem = requested.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init)
            let item = parts.count == 2 ? (typedItem.flatMap { $0.lowercased() == parts[1].lowercased() ? $0 : nil } ?? parts[1]) : nil
            return (first, item, canonical)
        }
        let named = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action, named.isEmpty, homeItems.contains(canonical) || canonical == "app" else { return nil }
        return canonical == "app" ? ("", nil, "home") : ("home", canonical, "home." + canonical)
    }

    public static func place(page: String, item: String) -> (page: String, item: String) {
        var page = page.trimmingCharacters(in: .whitespacesAndNewlines)
        var item = item.trimmingCharacters(in: .whitespacesAndNewlines)
        // An alias resolves to a canonical page and a path splits once, so the steps end within a few; the bound only guards a cycle in the table.
        for _ in 0..<8 {
            guard let next = step(page: page, item: item, action: false) else { break }
            page = next.page
            if let named = next.item { item = named }
        }
        return (AppDoorNames.resolve(page), item)
    }

    public static let items: [String: [String: String]] = [
        "chat": ["<conversation id>":
            "background read: page:chat, item:<conversation id>; composer, latest 8 messages (args {limit}: max 16), and chat.reply eligibility. "
                 + """
                     Resolve with chat.list; older history: chat.search {session_id, sort:newest, limit:12}, no query; follow next_call. chat.message \
                     expands clipped bodies. Screen controls are separate actions.
                     """],
        "inbox": ["all": "compact notes and approval cards newest first, archived and dismissed too, up to 200; read a note or approval id for details and actions"],
        "cognition": ["capsule": "Thought summary from the Cognition page"],
        "desk": ["<exact title or handle>": "the matching Desk record; duplicate titles require the exact desk number"],
        "pairing": ["phone-senses": """
            Phone senses guide: last reported per-sense on/off, iOS permission, missing setup and exact phone Settings steps; observations with \
            source/time
            """],
        "diagnostics": ["doctor": "Summary of what Doctor found the last time it checked. Read the Diagnostics page for each finding."],
        "trust": ["backups": "The last local backup of NativeAgent and when each available restore point was created"],
        "connectors": ["secrets": "Which service connections have saved keys or other kept secrets"],
        "capabilities": ["<row id>": "the document a row opens (page:capabilities/<row id>), as its owner answers it on the Mac's page too"],
        "telegram": ["status": "the poller's health, config and log freshness; never tokens or ids"],
        "skills": ["<skill name>": "the built-in guidance, as ability.read reads it",
                   "census": "conversion progress and blockers, including preserved historical originals"],
        "tools": ["<ability id or name>": "what the ability declares, its status, versions and validation, and its code in pages",
                  "census": """
                      Abilities, persona procedures, senses and built-in guidance: what the agent grew, active/retired status, retained/waiting versions, \
                      conversion counterparts and cutover blockers.
                      """],
    ]
}
