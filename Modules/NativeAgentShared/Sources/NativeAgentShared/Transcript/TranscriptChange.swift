// Blueprint: | `TranscriptChange.swift` | `TranscriptChange`: one thing a step left changed, as itself: what it is about, its name and place, what became of it, whether it was left undone, the receipt its undo goes by, whether that can still be taken back, and for a setting which one it is and what it was; the newest change of a turn stands for each thing, and the newest failure beside it |

public struct TranscriptChange: Codable, Hashable, Sendable {
    public var about: String
    public var act: String
    public var title: String
    public var said: String
    public var link: String?
    public var left: Bool?
    public var tile: Int?
    public var receipt: String?
    public var takesBack: Bool?
    public var alternateName: String?

    public var undoLabel: String {
        if let alternateName { return "Put back as " + alternateName }
        return act == "files.trash" || act == "make.remove" ? "Put back" : "Take back"
    }
    public var was: String?

    public init(about: String, act: String, title: String, said: String, link: String? = nil, left: Bool? = nil, tile: Int? = nil,
                receipt: String? = nil, was: String? = nil) {
        (self.about, self.act, self.title, self.said) = (about, act, title, said)
        (self.link, self.left, self.tile, self.receipt, self.was) = (link, left, tile, receipt, was)
    }

    public var line: String { title + " · " + said }

    public static let settingMark = "setting:"
    public var setting: String? {
        left != true && link != nil && about.hasPrefix(Self.settingMark) ? String(about.dropFirst(Self.settingMark.count)) : nil
    }

    static func standing(_ steps: [[[TranscriptChange]]], running: Bool) -> [[[Int]]] {
        var landed: Set<String> = [], undone: Set<String> = [], done: Set<String> = []
        var kept: [[[Int]]] = steps.map { $0.map { _ in [] } }
        for run in steps.indices.reversed() {
            for step in steps[run].indices.reversed() {
                for index in steps[run][step].indices.reversed() {
                    let change = steps[run][step][index]
                    if change.left == true {
                        guard !running, !landed.contains(change.about), change.about != change.act || !done.contains(change.act)
                        else { continue }
                        if undone.insert(change.about).inserted { kept[run][step].append(index) }
                    } else {
                        done.insert(change.act)
                        if landed.insert(change.about).inserted || change.receipt != nil && ["files.trash", "make.remove"].contains(change.act) { kept[run][step].append(index) }
                    }
                }
                kept[run][step].reverse()
            }
        }
        return kept
    }
}
