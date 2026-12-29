import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkRound+Look.swift` | Which kind of round of aimed work opens and the words it opens on: a fresh look, given only the aim, what it is compared against and what there is, with the call that opens each thing, what the user said of it and the tries kept unshown; a round that makes, which goes on from what the look found; or one a result came back to |

extension WorkRound {
    enum Kind: Sendable { case look, result, making }

    static func kind(_ happenings: [Happening], of item: DeskItem?) -> Kind {
        if let item, !happenings.isEmpty, happenings.allSatisfy({ opensLook($0, of: item) }) { return .look }
        return happenings.contains { $0.kind == .returned } ? .result : .making
    }

    static func opensLook(_ happening: Happening, of item: DeskItem) -> Bool {
        guard item.opensLook, happening.kind == .moment, happening.subject == "queue:" + item.handle,
              !MyQueue.isRoomLoss(happening), !MyQueue.isPursuitReturn(happening) else { return false }
        guard MyQueue.isCausalMoment(happening) else { return true }
        if case .at(_)? = item.step?.causalWait?.trigger { return true }
        return false
    }

    static func opens(_ item: DeskItem, as kind: Kind, dataRoot: URL) async -> String {
        kind == .look ? looking(item, kept: await kept(item, dataRoot: dataRoot), dataRoot: dataRoot) : making(item, dataRoot: dataRoot)
    }

    private static func kept(_ item: DeskItem, dataRoot: URL) async -> [String] {
        let studio = MakeStudio(dataRoot: dataRoot)
        var refs: [String] = [], lines: [String] = []
        for ref in standing(item, dataRoot: dataRoot).compactMap({ DeskThing.madeRef($0.name) }) where !refs.contains(ref) { refs.append(ref) }
        for ref in refs.prefix(thingsShown) {
            guard let meta = try? studio.readMeta(ref) else { continue }
            let told = await studio.told(meta)
            if !told.isEmpty { lines.append("The user said of \(studio.name(meta)): " + told.map(\.line).joined(separator: "; ") + ". Say of each by name whether it holds now.") }
        }
        let unshown = (try? studio.unshown(of: item.handle)) ?? []
        if !unshown.isEmpty {
            lines.append("Tries kept with it and not shown: " + unshown.suffix(thingsShown).joined(separator: ", ")
                + (unshown.count > thingsShown ? " and \(unshown.count - thingsShown) more" : "") + ".")
        }
        return lines
    }

    private static func looking(_ item: DeskItem, kept: [String], dataRoot: URL) -> String {
        let name = "desk." + item.alias
        var lines = ["A fresh look at \(name), \(item.plainTitle)."]
        lines += aimed(item, dataRoot: dataRoot)
        let things = standing(item, dataRoot: dataRoot)
        if !things.isEmpty {
            let shown = things.prefix(thingsShown).map { look($0, dataRoot: dataRoot) }
            lines.append("What there is: " + shown.joined(separator: "; ") + (things.count > thingsShown ? "; and \(things.count - thingsShown) more" : "") + ".")
        } else if let found = item.round?.left, found.kind == .found {
            lines.append("What there is: " + found.words)
        } else {
            lines.append("No file or made thing is kept with it" + (item.round?.newest.map { "; the newest came through " + $0 } ?? "") + ". Find it as it stands now.")
        }
        lines += kept
        lines.append("Open it and its sources. For named evidence, script app.make.read({evidence}).evidence for changes and values. Judge independently. Choose the closest with queue.update {id:\"\(name)\", best:{ref, version}} "
            + "or best:\"<words>\" outside Make. Change nothing else. If met, desk.close {handle:\"\(name)\"} giving what you saw. "
            + "Otherwise say only what's off and where in one or two sentences for the next round.")
        return lines.joined(separator: " ") + MyQueueReady.provenance(item.step, dataRoot: dataRoot)
    }

    static func making(_ item: DeskItem, dataRoot: URL) -> String {
        var lines: [String] = []
        if item.round?.outcome == .looked { lines.append("A fresh look was just taken, and what it found off is the last thing said here. Go on from that.") }
        lines += aimed(item, dataRoot: dataRoot)
        if let newest = item.round?.newest, newest != item.step?.best?.words { lines.append("The newest: \(newest).") }
        if let unless = item.aim?.unless { lines.append("It is let go if: \(unless).") }
        lines.append("Make the next version beside the best. make.add checked takes keys from reads. Left open, it gets a fresh look without this context. "
            + "If met, open it beside its sources and desk.close with what you saw. If only something else can move it, wait on that.")
        if item.isPursuit { lines.append(ownRounds) }
        return lines.joined(separator: " ")
    }

    private static let thingsShown = 8

    private static let ownRounds = "This one is your own, for your own time. A round got further when it made something, when it wrote down what it found "
        + "out outside your own records and named the page or file, or when a hand of yours went through for the first time, tried on a scratch document "
        + "of your own and never on the user's things. A second round in a row with none of these lets it go."

    private static func aimed(_ item: DeskItem, dataRoot: URL) -> [String] {
        guard let aim = item.aim else { return [] }
        let chosen = (try? item.step?.best?.standing(in: dataRoot))?.words ?? item.step?.best.map { "Chosen so far: " + $0.words }
        return ["It is met when: \(aim.met).",
                aim.against.map { "Compared against: \($0)." } ?? "Nothing is named to compare it against; find what the user would hold it up to."]
            + [chosen.map { $0 + "." }].compactMap { $0 }
    }

    private static func standing(_ item: DeskItem, dataRoot: URL) -> [DeskThing] {
        var names = item.round?.owed ?? [], chosen: [DeskThing] = []
        switch item.step?.best {
        case .made(let ref, let version)?: chosen = [.made(ref, version: version)]
        case .words(let place)? where DeskThing.isPlace(place) && !names.contains(place): names.insert(place, at: 0)
        case .words?, nil: break
        }
        let there = names.compactMap { try? DeskThing.standing($0, in: dataRoot) }.filter { !$0.absent || DeskThing.madeRef($0.name) == nil }
        return chosen.filter { !there.contains($0) } + there
    }
}
