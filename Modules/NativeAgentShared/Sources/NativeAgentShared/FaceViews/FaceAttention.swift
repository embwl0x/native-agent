import Foundation
import Observation
import SwiftUI
// Blueprint: | `FaceAttention.swift` | `FaceAttention`: what the user points at in one face, held by its page session so it lives through redraws and goes with a pane: a canvas name explored independently of the question until Ask attaches it by showing, the name under the pointer or keyboard focus (and, on a chart, its link and the reading there), else the one a click holds until another click, a click on empty ground, Escape or a version without that name; what is held is told to a pane's body, one telling at a time in order, and, when a person's own press or key held it, is what the conversation its door speaks in has in the user's hand (`ConversationHand`, `FaceDoor.hand`), or the very thing its owner says that name is (`asks`, a charted table's row), let go there when the face lets go; the drag a mark is held by, which Escape ends first; and `FaceAttentionGround`, there only while something is held: empty ground whose click lets go, and Escape in its window |

@MainActor @Observable public final class FaceAttention: FaceEscapeHolder {
    struct Mark: Equatable {
        var name: String?
        var link: String?
        var x: PartFace.Chart.X?
        var point: InHand.Point?
        var drawing: String?
    }

    public nonisolated static let recedes = 0.45
    public nonisolated static let wordsRecede = 0.6
    public nonisolated static let recedesClearly = 0.7

    private var under: Mark?
    private var held: Mark?
    @ObservationIgnored private var by: AnyHashable?
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored public var tell: (@MainActor (String?) -> @MainActor () async -> Void)?
    var showing: String? {
        didSet {
            guard let showing, oldValue != showing else { return }
            if let drawing = held?.drawing, drawing != showing { letGo() }
            if explored?.drawing != showing { explored = nil }
        }
    }
    @ObservationIgnored private var drawnAt: String?

    public func reading(_ drawing: ViewDrawing, hand: FaceHandPlace?) {
        showing = drawing.view.showing
        drawnAt = drawing.at.ISO8601Format()
        speaks = hand
    }

    var speaks: FaceHandPlace?
    var asks: (@MainActor (String) -> Void)?
    @ObservationIgnored private weak var taken: ConversationHand?
    @ObservationIgnored private var pressed = false
    private(set) var grabbed = false
    @ObservationIgnored private var restore: (@MainActor () -> Void)?

    private var explored: Mark?
    var canvasSelection: String? { explored?.name ?? holding }
    private var now: Mark? { under ?? explored ?? held }

    func explore(_ name: String) {
        explored = Mark(name: name, drawing: showing)
        under = nil
    }

    func attach(_ name: String, to place: (hand: ConversationHand, page: String)) {
        let start = showing.map { InHand.Place(block: TranscriptBlockID.view($0)) }
        place.hand.take(InHand(.view, line: name, message: "", start: start, words: name, page: place.page))
        explore(name)
        AccessibilityNotification.Announcement("Attached to question " + name).post()
    }

    var name: String? { now?.name }
    public var heldPoint: InHand.Point? { held?.point }
    var currentPoint: InHand.Point? { now?.point }
    public var holding: String? { held?.name }

    func x(on link: String) -> PartFace.Chart.X? {
        guard let now, now.link == link else { return nil }
        return now.x
    }

    func point(_ name: String?, link: String? = nil, x: PartFace.Chart.X? = nil, point: InHand.Point? = nil, by source: AnyHashable) {
        if name == nil && x == nil && point == nil {
            guard by == source else { return }
            by = nil
            if under != nil { under = nil }
            return
        }
        by = source
        let next = Mark(name: name, link: link, x: x, point: point)
        if under != next { under = next }
    }

    func hold(_ name: String?, link: String? = nil, x: PartFace.Chart.X? = nil, point: InHand.Point? = nil, canvas: Bool = false, byPerson: Bool = NativePersonInput.isPressing) {
        if canvas, !byPerson, let name { return explore(name) }
        explored = nil
        var point = point
        if point != nil {
            point?.showing = showing
            if let drawnAt { point?.at = drawnAt }
        }
        let told = held?.name == name
        if told, held?.point == point, x == nil || held?.x == x {
            letGo()
            return
        }
        held = Mark(name: name, link: link, x: x, point: point, drawing: canvas ? showing : nil)
        pressed = byPerson
        if !told { say(name) }
        if pressed, let name, let asks { asks(name) } else if let place = speaks?() { take(into: place) }
    }

    func ask(about name: String, point: InHand.Point? = nil) {
        if held?.name == name && held?.point == point { asks?(name) }
        else { hold(name, link: now?.link, x: now?.x, point: point, byPerson: true) }
    }

    public func takes(_ thing: InHand, into hand: ConversationHand) {
        if let taken, taken !== hand { taken.letGo(of: self) }
        taken = hand
        hand.take(thing, on: self)
    }

    private func take(into place: (hand: ConversationHand, page: String)) {
        guard pressed, let held, let line = held.point?.line ?? held.name else { return }
        if let drawing = held.drawing, drawing != showing { return }
        if let taken, taken !== place.hand { taken.letGo(of: self) }
        taken = place.hand
        let start = (heldPoint?.showing ?? held.drawing).map { InHand.Place(block: TranscriptBlockID.view($0)) }
        place.hand.take(InHand(.view, line: line, message: "", start: start, words: held.name, page: place.page).pointing(at: heldPoint), on: self)
    }

    func mark() -> (@MainActor (ConversationHand, InHand) -> Void)? {
        guard let held else { return nil }
        return { [weak self] hand, thing in
            guard let self, self.held == nil, held.drawing == nil || held.drawing == self.showing else { return hand.take(thing) }
            (self.held, pressed, taken) = (held, true, hand)
            say(held.name)
            hand.take(thing, on: self)
        }
    }

    @discardableResult public func letGo() -> Bool {
        let looked = explored != nil
        explored = nil
        guard held != nil else { return looked }
        held = nil
        under = nil
        say(nil)
        taken?.letGo(of: self)
        taken = nil
        return true
    }

    func reserve(through door: any FaceDoor) -> HandTake? {
        if let hand = door.hand { speaks = hand }
        guard let place = speaks?() else { return nil }
        if !place.hand.holds(self) { take(into: place) }
        return place.hand.reserve()
    }

    func drawn(_ names: Set<String>) {
        if let name = explored?.name, !names.contains(name) { self.explored = nil }
        if let name = held?.name, !names.contains(name) {
            if held?.point == nil { letGo() } else {
                held?.name = nil
                say(nil)
            }
        }
        if let name = under?.name, !names.contains(name) { under = nil }
    }

    func grab(_ restore: @escaping @MainActor () -> Void) { (self.restore, grabbed) = (restore, true) }

    func ungrab() {
        restore = nil
        if grabbed { grabbed = false }
    }

    public func putBack() -> Bool {
        guard let restore else { return false }
        restore()
        return true
    }

    func retell() { say(holding) }

    private func say(_ name: String?) {
        guard let telling = tell?(name) else { return }
        let before = self.telling
        self.telling = Task {
            await before?.value
            await telling()
        }
    }
}

struct FaceAttentionGround: View {
    let attention: FaceAttention

    var body: some View {
        ZStack {
            if attention.heldPoint != nil || attention.canvasSelection != nil {
                Color.clear.contentShape(Rectangle()).onTapGesture { attention.letGo() }.accessibilityHidden(true)
            }
            #if os(macOS)
            if attention.heldPoint != nil || attention.canvasSelection != nil || attention.grabbed { FaceEscape(holder: attention).accessibilityHidden(true) }
            #endif
        }
    }
}
