import CoreGraphics
import SwiftUI
// Blueprint: | `FacePageScroll.swift` | A page's one scroll: `FacePageFrame`, what a door supplies around it (the column its pinned strip stands in, the dress on the scroll view, the column its content stands in, and the lines before the first section), so a `FaceView` given one keeps its find field and the tools it opens with above the scroll and only the rest scrolls, or, where the door pins nothing (`pins`), scrolls them with the rest under the heading it supplies (`head`), the find field staying at the top while it is typed in or holds words (`FaceFilterPlace`), the same scroll while the page waits, reads, grows or fails; `FaceScroll`, the reveal of a row by its item handed to its rows (`faceScroll`), which also makes their stacks lazy; and `FaceMarks`, where the rows and blocks built now stand in the page and the one line everything else moves around: the item at the top and how far into it, or past its end, taken from the user's own scrolls and choices and written in the page's record (a page they have not yet touched stays at its top and keeps no place, however it is laid out or resized); a change of their own starts from where the page then stands and leaves the line where it comes to rest; when rows come, go or grow above it or the width changes the scroll is moved by what it moved, an item that leaves hands the line to the nearest one still there without moving it, and a page shown again seeks the line its record kept, an item not built yet revealed first; while a change of the page is settling (`settles`) what the scroll moves by is handed to `carry`, so the row being read stands still under the user's eye as the others move |

public struct FacePageFrame {
    let head: AnyView?
    let pins: Bool
    let lead: AnyView?
    let strip: (AnyView) -> AnyView
    let scroll: (AnyView) -> AnyView
    let content: (AnyView) -> AnyView

    public init(head: AnyView? = nil, pins: Bool = true, lead: AnyView? = nil, strip: @escaping (AnyView) -> AnyView = { $0 }, scroll: @escaping (AnyView) -> AnyView = { $0 },
                content: @escaping (AnyView) -> AnyView = { $0 }) {
        self.head = head; self.pins = pins; self.lead = lead; self.strip = strip; self.scroll = scroll; self.content = content
    }
}

struct FaceScroll: Equatable {
    private let to: @MainActor (FaceItemID, UnitPoint?) -> Void

    init(_ to: @escaping @MainActor (FaceItemID, UnitPoint?) -> Void) { self.to = to }

    @MainActor func callAsFunction(_ item: FaceItemID, anchor: UnitPoint? = nil) { to(item, anchor) }

    static func == (lhs: FaceScroll, rhs: FaceScroll) -> Bool { true }
}

struct FaceReach: Equatable, Sendable {
    let top: CGFloat
    let view: CGFloat
    let inset: CGFloat
    let content: CGFloat

    init(_ geometry: ScrollGeometry) {
        inset = geometry.contentInsets.top
        top = geometry.contentOffset.y + inset
        view = geometry.containerSize.height - inset - geometry.contentInsets.bottom
        content = geometry.contentSize.height
    }

    var end: CGFloat { max(0, content - view) }
}

@MainActor final class FaceMarks {
    private var frames: [FaceItemID: CGRect] = [:]
    private var stands: Set<FaceItemID> = []
    private var reach: FaceReach?
    private var moving = false
    private var asked = false
    private var sent: CGFloat?
    private var tries = 0
    private(set) var seeking = false { didSet { if oldValue, !seeking { settled?() } } }
    private var addsInset: Bool?
    private(set) var held: FacePlace? {
        didSet {
            guard let held else { return }
            record?.place = held
            record?.scrollAnchor = held.item
        }
    }
    var record: FaceRecord?
    var reveal: FaceScroll?
    var to: ((CGFloat) -> Void)?
    var settled: (() -> Void)?
    var carry: ((CGFloat, Animation) -> Void)?
    private(set) var came: [FaceItemID: CGFloat] = [:]
    private var settling: Animation?
    private var passed = true
    private var lent: CGFloat = 0
    private var own = false

    func settles(_ curve: Animation?, _ moves: [FaceItemID: FaceMove], by doer: NativeAgentMotion.Doer) {
        own = doer == .user && !seeking
        if own, held != nil, let reach { adopt(reach) }
        settling = curve
        passed = false
        lent = 0
        came = curve == nil ? [:] : Dictionary(moves.compactMap { old, home in frames[old].map { (home.to, $0.minY) } }, uniquingKeysWith: { first, _ in first })
    }

    func passes() {
        passed = true
        if !asked { settling = nil }
    }

    func mark(_ item: FaceItemID, _ frame: CGRect?) {
        let was = frames[item]
        frames[item] = frame
        if let frame, item == held?.item, was?.minY != frame.minY || was?.height != frame.height { pull() }
    }

    func seek(_ place: FacePlace?) {
        guard let place else { return }
        rest()
        held = place
        seeking = true
        pull()
    }

    func rest() { reached(); seeking = false }

    private func reached() {
        asked = false
        sent = nil
        tries = 0
        if passed { settling = nil }
    }

    func here() {
        rest()
        if let reach { adopt(reach) }
    }

    func stand(_ was: [FaceItemID], _ now: [FaceItemID]) {
        stands = Set(now)
        if let held, let reach, !stands.contains(held.item), let index = was.firstIndex(of: held.item) {
            let here = { [frames, stands] (item: FaceItemID) in stands.contains(item) && frames[item] != nil }
            let next = was.dropFirst(index + 1).first(where: here) ?? was.prefix(index).last(where: here)
            if let next, let frame = frames[next] { self.held = FacePlace(item: next, at: reach.top, in: frame) }
        }
        pull()
    }

    func moved(_ phase: ScrollPhase) {
        let was = moving
        moving = phase == .tracking || phase == .interacting || phase == .decelerating
        if moving {
            settling = nil
            rest()
        } else if was { here() }
    }

    func scrolled(_ now: FaceReach) {
        let old = reach
        reach = now
        guard let old, old.top != now.top else { return pull() }
        if let settling, !moving {
            let unasked = now.top - old.top - lent
            lent = 0
            if abs(unasked) >= 1 { carry?(unasked, settling) }
        }
        if asked, tries < 6 {
            if let sent, addsInset == nil, now.inset > 1, now.top < now.end - 1 {
                addsInset = abs(now.top - sent - now.inset) < abs(now.top - sent)
            }
            asked = false
            sent = nil
            tries += 1
            return pull()
        }
        if !own, !moving {
            if held == nil, now.view != old.view || now.inset != old.inset || now.content != old.content { return }
            if now.content < old.content, now.top >= now.end - 1 { return }
        }
        rest()
        adopt(now)
    }

    private func pull() {
        guard !moving, let held, let reach else { return }
        guard let frame = frames[held.item] else {
            if stands.contains(held.item), !asked { asked = true; reveal?(held.item, anchor: .top) }
            return
        }
        let place = max(0, held.line(in: frame))
        let line = min(place, reach.end)
        guard abs(line - reach.top) >= 1 else {
            reached()
            if place - line < 1 { seeking = false }
            return
        }
        guard sent != line else { return }
        asked = true
        sent = line
        if let settling {
            lent += line - reach.top
            carry?(line - reach.top, settling)
        }
        to?(addsInset == true ? line - reach.inset : line)
    }

    private func adopt(_ now: FaceReach) {
        guard held != nil || now.top >= 1 else { return }
        if let held, let frame = frames[held.item], abs(held.line(in: frame) - now.top) < 1 { return }
        let above = frames.filter { $0.value.minY <= now.top + 1 }.max { $0.value.minY < $1.value.minY }
        guard let (item, frame) = above ?? frames.min(by: { $0.value.minY < $1.value.minY }) else { return }
        held = FacePlace(item: item, at: now.top, in: frame)
    }
}

struct FaceMark: ViewModifier {
    let item: FaceItemID
    let marks: FaceMarks

    func body(content: Content) -> some View {
        content.id(item)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FacePlace.space)) } action: { marks.mark(item, $0) }
            .onDisappear { marks.mark(item, nil) }
    }
}

extension EnvironmentValues {
    @Entry var faceScroll: FaceScroll? = nil
}
