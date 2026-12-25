import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `PresentationMemory.swift` | One reading of the user's decisive presentation choices for behavior, Memories and reflection |

public struct PresentationMemory: Sendable {
    let choice: PresentationChoice
    let answers: [PresentationAnswer]

    static func id(for owner: UUID) -> String { "hands-" + owner.uuidString }
    public var id: String { Self.id(for: answers[0].owner) }

    var restrained: Bool {
        Expectation.stands(hits: answers.filter(\.tookBack).count, tries: answers.count, cHit: 1, cMiss: 1).stands
    }

    public static func permits(_ surface: String?) -> Bool {
        MemoryRecordDisclosurePolicy.classify(personaID: nil, status: "active", lifecycle: nil, tags: nil, metadata: nil)?
            .permits(surface: surface, personaID: nil) == true
    }

    public var title: String { Self.words(choice, restrained: restrained) }

    public var detail: String {
        let back = answers.filter(\.tookBack).count
        let other = answers.count - back
        func times(_ n: Int) -> String { n == 1 ? "once" : "\(n) times" }
        switch choice {
        case .screen:
            return [back > 0 ? "You closed Work \(times(back)) when I opened Screen." : nil,
                    other > 0 ? "You opened Screen yourself \(times(other)) while I had a preview." : nil]
                .compactMap { $0 }.joined(separator: " ")
        case .follow(let origin, let landing):
            return [back > 0 ? "You went back to \(Self.page(origin)) \(times(back)) after I took you to \(Self.page(landing))." : nil,
                    other > 0 ? "You went to \(Self.page(landing)) yourself \(times(other)) when I stayed on \(Self.page(origin))." : nil]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    public var document: String {
        let occasions = answers.enumerated().map { index, answer in
            let line: String
            switch choice {
            case .screen:
                line = answer.tookBack ? "I opened Screen and you closed Work." : "I left Work closed and you opened Screen."
            case .follow(let origin, let landing):
                line = answer.tookBack ? "I went to \(Self.page(landing)) and you returned to \(Self.page(origin))."
                    : "I stayed on \(Self.page(origin)) and you went to \(Self.page(landing))."
            }
            return "\(index + 1). \(line)"
        }
        return ([title, detail, "What I saw, oldest first"] + occasions).joined(separator: "\n\n")
    }

    public func matches(_ query: String) -> Bool {
        let kind = choice == .screen ? "Work pane Screen Advanced Chat preview" : "window follow"
        return ("\(kind) \(title) \(detail)").localizedCaseInsensitiveContains(query)
    }

    static func words(_ choice: PresentationChoice, restrained: Bool) -> String {
        switch choice {
        case .screen:
            restrained ? "I leave Work closed when I have a live preview in Advanced Chat."
                : "I open Screen for a live preview when Work is closed in Advanced Chat."
        case .follow(let origin, let landing):
            (restrained ? "I learned not to take you from \(page(origin)) to \(page(landing))."
                : "I used to take you from \(page(origin)) to \(page(landing)).") + " Now I show it beside our talk."
        }
    }

    private static func page(_ id: String) -> String {
        if id == "inbox" { return QuietToolPage.inbox.title }
        if let page = QuietToolPage.page(named: id) { return page.title }
        let name = id.prefix(64).filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        return name.isEmpty ? "another page" : String(name)
    }
}
