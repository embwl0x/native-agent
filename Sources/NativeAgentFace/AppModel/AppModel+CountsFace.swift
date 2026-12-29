import NativeAgentShared
// Blueprint: | `AppModel+CountsFace.swift` | What waits on the user, and the one line for that or what is new, as the Mac face reads it, and per-control selections of panel freshness and statuses |

extension AppModel {
    func countPart<Part: Equatable>(_ name: String, _ part: @escaping (CountsFace?) -> Part) -> Part {
        face.slot(.counts).select(name, as: CountsFace.self, part)
    }

    var waitingList: WaitingFace { countPart("waiting") { $0?.waiting ?? WaitingFace() } }

    var forYou: String? { countPart("forYou") { $0?.words } }
    var news: NewsFace? { countPart("news") { $0?.news } }

    var waitingOnPerson: Bool? {
        countPart("waiting.any") { face in
            guard let list = face?.waiting, list.isRead else { return nil }
            return list.matters.isEmpty ? (list.isWhole ? false : nil) : true
        }
    }

    func panelIsReading(_ item: SidebarItem) -> Bool {
        countPart("panel.reading.\(item.rawValue)") { face in
            face?.panels.panels[item.rawValue]?.isReading ?? true
        }
    }

}
