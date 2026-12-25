import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeWall.swift` | `MadeWall`: every made piece as its own picture at its own shape, newest first, under the day it was made; only the tiles near the screen are there at all, so forty and four hundred scroll alike; at the top a new piece springs in and the rest move over, and further down the tile being looked at stays where it is while they do; and what it last laid out and where that hangs in the room, kept beside it (`MadeReading`) |

struct MadeWall: View {
    let pieces: [FaceMakeVersion]
    @Environment(MadeStage.self) private var stage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)
    @State private var band = 0
    @State private var reading = MadeReading()

    private static let inset = WorkPane.inset

    var body: some View {
        GeometryReader { proxy in
            let layout = reading.wall(pieces, width: proxy.size.width - Self.inset.leading - Self.inset.trailing)
            let step = max(1, proxy.size.height / 2)
            let top = quietOffscreenRead ? 0 : CGFloat(band) * step
            ScrollView {
                ZStack(alignment: .topLeading) {
                    ForEach(layout.days(from: top - step, to: top + step * 4)) { day in
                        Text(day.words).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1)
                            .frame(width: day.frame.width, height: day.frame.height, alignment: .leading)
                            .offset(x: day.frame.minX, y: day.frame.minY)
                            .transition(.opacity)
                    }
                    ForEach(layout.tiles(from: top - step, to: top + step * 4)) { tile in
                        MadeTile(version: tile.version, frame: tile.frame, away: stage.piece == tile.id && stage.flies) { stage.press(tile.id, version: $0) }
                            .offset(x: tile.frame.minX, y: tile.frame.minY)
                            .transition(reading.arrived.contains(tile.id) ? NativeAgentMotion.pop(reduceMotion: reduceMotion) : .identity)
                    }
                }
                .frame(width: max(0, proxy.size.width - Self.inset.leading - Self.inset.trailing), height: layout.height, alignment: .topLeading)
                .animation(reading.scrolled ? nil : Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: pieces.map(\.reference))
                .padding(Self.inset)
            }
            .scrollPosition($position)
            .scrollIndicators(.never)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
            .onScrollGeometryChange(for: CGPoint.self, of: { geometry in
                let insets = geometry.contentInsets, most = geometry.contentSize.height + insets.top + insets.bottom - geometry.containerSize.height
                return CGPoint(x: geometry.contentOffset.y + insets.top, y: max(0, most))
            }, action: { _, now in
                (reading.offset, reading.most) = (now.x, now.y)
                let near = Int(max(0, now.x / step))
                if band != near { band = near }
                stage.hung()
            })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MadeStage.room)) } action: { now in
                reading.view = now
                stage.hung()
            }
            .onChange(of: reading.laid) { _, _ in
                if let kept = reading.takeKept() { position.scrollTo(y: kept) }
                stage.hung()
            }
            .onAppear(perform: hang)
            .onDisappear { stage.hangs[.wall] = nil }
        }
    }

    private func hang() {
        let reading = reading, position = $position
        stage.hangs[.wall] = { reference, bring in
            if bring, let top = reading.bringing(reference) { position.wrappedValue.scrollTo(y: top) }
            return reading.place(of: reference)
        }
    }
}

@MainActor
final class MadeReading {
    private(set) var layout = MadeLayout(wall: [], width: 0)
    private(set) var arrived: Set<String> = []
    private(set) var laid = 0
    var origin = CGPoint.zero
    var view: CGRect?
    var offset: CGFloat = 0
    var most: CGFloat = 0
    private var kept: CGFloat?
    private var from: (pieces: [FaceMakeVersion], width: CGFloat, strip: Bool, day: DateComponents)?
    private var known: Set<String> = []

    var scrolled: Bool { offset > WorkPane.inset.top }

    func wall(_ pieces: [FaceMakeVersion], width: CGFloat) -> MadeLayout { lay(pieces, width: width, strip: false) }
    func strip(_ pieces: [FaceMakeVersion], width: CGFloat) -> MadeLayout { lay(pieces, width: width, strip: true) }

    func place(of reference: String) -> CGRect? {
        guard let frame = layout.frame(of: reference) else { return nil }
        guard let view else { return frame.offsetBy(dx: origin.x, dy: origin.y) }
        return frame.offsetBy(dx: view.minX + WorkPane.inset.leading, dy: view.minY + WorkPane.inset.top - offset)
    }

    func bringing(_ reference: String) -> CGFloat? {
        guard let view, let frame = layout.frame(of: reference), let now = place(of: reference), now.minY < view.minY || now.maxY > view.maxY else { return nil }
        offset = min(max(0, frame.midY + WorkPane.inset.top - view.height / 2), most)
        return offset
    }

    func takeKept() -> CGFloat? {
        defer { kept = nil }
        return kept
    }

    private func lay(_ pieces: [FaceMakeVersion], width: CGFloat, strip: Bool) -> MadeLayout {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        if let from, from.width == width, from.strip == strip, from.day == day, from.pieces == pieces { return layout }
        let now = Set(pieces.map(\.reference)), before = layout
        arrived = from == nil ? [] : now.subtracting(known)
        known = now
        from = (pieces, width, strip, day)
        layout = strip ? MadeLayout(strip: pieces, width: width) : MadeLayout(wall: pieces, width: width)
        laid += 1
        if view != nil, scrolled, let looked = before.tiles.first(where: { $0.frame.maxY + WorkPane.inset.top > offset && now.contains($0.id) }),
           let next = layout.frame(of: looked.id) {
            offset += next.minY - looked.frame.minY
            kept = offset
        }
        return layout
    }
}
