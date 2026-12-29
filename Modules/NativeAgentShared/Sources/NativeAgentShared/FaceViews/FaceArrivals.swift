import SwiftUI

// Blueprint: | `FaceArrivals.swift` | `FaceArrivals`: what a face was given and what it draws of it (`GivenFace`), and the one place a change to what is drawn is named, a row matched by its own id wherever it now stands on the page, unless its address says it is another thing (`Row.same`): arrived, moved, changed or left, and whose doing it was (the user's when an act of theirs began or ended since, or only what they folded changed). The user's goes in at once; the world's waits while a finger or the pointer is pressing there and the newest goes in when it lets go, except in a pane, whose words are asked about as they were shown. A first draw, another session, a page out of sight and what Find leaves move nothing in sight, but which row went where is worked out every time, so what is held for a row follows it. In a list, whose rows move only in the change that made them, what is given goes in inside its own animation |

struct GivenFace: Equatable {
    let face: PartFace
    let levers: [PartFace.Section]
    let words: String?
    let keyed: [PartFace.Section]
    let reading: String?
    var isBare: Bool { face.sections.isEmpty && levers.isEmpty && keyed.isEmpty }
}

struct FaceMove {
    let to: FaceItemID
    let down: Bool
    let row: PartFace.Row
}

extension PartFace.Row {
    func same(as other: Self) -> Bool { id == other.id && (open == nil || other.open == nil || open == other.open) }

    func offers(_ sent: FaceActSubmission) -> Bool {
        ((actions ?? []) + (ask.map { [$0.button(on: FaceView.door)] } ?? [])).contains { $0.id == sent.action && sent.expectedCall.matches($0.call) }
    }
}

@MainActor final class FaceArrivals {
    private(set) var drawn: GivenFace?
    private(set) var moves: [FaceItemID: FaceMove] = [:]
    var redraw: (() -> Void)?
    var laid: [String: [PartFace.Section]] = [:]
    private var newest: GivenFace?
    private var session: FacePageSession?
    private var sections: [FaceDrawn] = []
    private var hand = 0
    private var doer = NativeAgentMotion.Doer.user

    func look(_ given: GivenFace, for session: FacePageSession, in list: Bool, press: FacePress) {
        newest = given
        if self.session !== session {
            self.session = session
            sections = []
            laid = [:]
            drawn = nil
        }
        guard let drawn, !drawn.isBare else { return take(given) }
        guard given != drawn, !list else { return }
        if waits(on: press) { press.wait(self) { [weak self] in self?.redraw?() } } else { take(given) }
    }

    func arrive(press: FacePress) {
        guard let newest, newest != drawn else { return }
        if waits(on: press) { return press.wait(self) { [weak self, weak press] in if let press { self?.arrive(press: press) } } }
        NativeAgentMotion.show(.changed, by: whose) {
            take(newest)
            redraw?()
        }
    }

    func motion(to now: [FaceDrawn], marks: FaceMarks, still: Bool, unseen: () -> Bool, reduceMotion: Bool) -> Animation? {
        defer { doer = .user }
        guard now != sections else { return nil }
        let old = sections
        sections = now
        moves = [:]
        let change = named(old, now)
        let curve: Animation? = still || old.isEmpty || now.isEmpty || unseen() ? nil : Animation.respecting(NativeAgentMotion.feel(change, by: doer).curve, reduceMotion: reduceMotion)
        marks.settles(curve, moves, by: doer)
        return curve
    }

    private var whose: NativeAgentMotion.Doer { session?.hand == hand ? .world : .user }

    private func waits(on press: FacePress) -> Bool { whose == .world && session?.presented == nil && press.isDown }

    private func take(_ given: GivenFace) {
        doer = whose
        hand = session?.hand ?? 0
        drawn = given
    }

    private func named(_ last: [FaceDrawn], _ next: [FaceDrawn]) -> NativeAgentMotion.Change {
        let old = last.flatMap(\.stands), now = next.flatMap(\.stands)
        guard old != now else { return .changed }
        let was = Set(old), stands = Set(now), before = Self.rows(last), here = Self.rows(next)
        let came = now.enumerated().filter { !was.contains($0.element) }
        let homes = Dictionary(grouping: came) { $0.element.row }
        var left = false
        for (place, item) in old.enumerated() where !stands.contains(item) {
            left = true
            guard let row = before[item] else { continue }
            for home in homes[item.row] ?? [] {
                guard let new = here[home.element], new.same(as: row) else { continue }
                moves[item] = FaceMove(to: home.element, down: home.offset >= place, row: new)
                break
            }
        }
        return !moves.isEmpty ? .moved : !came.isEmpty ? .arrived : left ? .left : .moved
    }

    private static func rows(_ sections: [FaceDrawn]) -> [FaceItemID: PartFace.Row] {
        Dictionary(sections.flatMap(\.lines).map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
    }
}
