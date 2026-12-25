import AppKit
import NativeAgentShared
import QuartzCore
import SwiftUI
// Blueprint: | `KGMapSurface.swift` | The knowledge map's one view, on Core Animation layers: a layer for each thing and each line, so a pan or a zoom moves the ground alone and a drag only what moved; what is pointed at, found or open stands in front while the rest recedes by `FaceAttention`'s measure; a change of the graph keeps a drag and where all stands, and only a newly open thing moves the camera; a page capture draws the same map once |

final class KGMapSurface: NSView {
    var map: KGMap?
    var spots: [CGPoint] = []
    var shown: [Bool] = []
    var found: Set<Int>?
    var selected: Int?
    private var lit: Set<String>?
    private var opened: String?
    var hovered: Int?
    var keyed: Int?
    var held: Int?
    var offscreen = false
    var calm = false
    var contrast = false
    var choose: (String) -> Void = { _ in }
    private(set) var camera = KGMapCamera(middle: .zero, zoom: 1)
    private var fitted = false

    private let world = CALayer()
    private let farLinks = CALayer(), nearLinks = CALayer(), farThings = CALayer(), nearThings = CALayer()
    private let ring = CALayer()
    private var things: [CALayer] = [], links: [CALayer] = []
    private var front: Set<Int> = [], frontLinks: Set<Int> = []
    let names = KGMapNames()

    var glide: KGMapGlide?
    var follow: KGMapFollow?
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    var drag: Drag?
    var pressed: Int?
    var marks: [KGMapMark] = []

    enum Drag {
        case ground(last: CGPoint)
        case thing(Int, from: CGPoint, moved: Bool)
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = ShellRadius.card
        for part in [farLinks, farThings, nearLinks, ring, nearThings] {
            part.allowsGroupOpacity = false
            world.addSublayer(part)
        }
        ring.isHidden = true
        layer?.addSublayer(world)
        layer?.addSublayer(names.layer)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Knowledge map")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { !offscreen }
    override func updateLayer() {}

    func show(_ next: KGMap, shown visible: Set<String>, found: Set<String>?, selected opened: String?) {
        let changed = map?.things != next.things
        let fresh = map?.links != next.links || (changed && map?.index != next.index)
        let was = (shown, self.found, selected), sought = lit != found
        (lit, self.opened) = (found, opened)
        if fresh { load(next) } else { map = next }
        shown = next.things.map { visible.contains($0.id) }
        self.found = found.map { Set($0.compactMap { next.index[$0] }) }
        selected = opened.flatMap { next.index[$0] }
        if changed, !fresh {
            for (at, mark) in marks.enumerated() { mark.setAccessibilityLabel(next.things[at].name) }
            names.forget()
            paint()
        }
        guard fresh || changed || was != (shown, self.found, selected) else { return }
        atOnce {
            for (at, layer) in things.enumerated() { layer.isHidden = !shown[at] }
            for (at, layer) in links.enumerated() { layer.isHidden = !shown[next.links[at].from] || !shown[next.links[at].to] }
        }
        if fresh || was.0 != shown { names.forget() }
        stand()
        if bounds.width > 1, !fitted { settleCamera() }
        if KGMapPlace.sought != opened { seek() } else if sought, let found = self.found, !found.isEmpty { reveal(found) }
        if offscreen { needsDisplay = true }
    }

    private func load(_ next: KGMap) {
        let before = map
        func carry(_ at: Int?) -> Int? { at.flatMap { before?.things[$0].id }.flatMap { next.index[$0] } }
        if follow != nil, carry(follow?.led) == nil { settleDrag() }
        follow = before.flatMap { follow?.carried(from: $0, to: next) }
        (held, hovered, keyed, pressed) = (carry(held), carry(hovered), carry(keyed), carry(pressed))
        if case .thing(let at, let from, let moved)? = drag { drag = carry(at).map { .thing($0, from: from, moved: moved) } }
        map = next
        spots = zip(next.things, next.spots).map { thing, initial in
            before?.index[thing.id].map { spots[$0] } ?? initial
        }
        front = []
        frontLinks = []
        marks = []
        names.forget()
        atOnce {
            (things + links).forEach { $0.removeFromSuperlayer() }
            things = next.things.indices.map { at in
                let dot = CALayer(), radius = next.things[at].radius
                dot.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
                dot.cornerRadius = radius
                dot.position = spots[at]
                farThings.addSublayer(dot)
                return dot
            }
            links = next.links.map { _ in
                let line = CALayer()
                line.anchorPoint = CGPoint(x: 0, y: 0.5)
                farLinks.addSublayer(line)
                return line
            }
            for at in links.indices { lay(at) }
        }
        paint()
    }

    func atOnce(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func lay(_ at: Int) {
        guard let map else { return }
        let from = spots[map.links[at].from], to = spots[map.links[at].to]
        let weight = (frontLinks.contains(at) ? 1.5 : 1) / names.zoom
        links[at].bounds = CGRect(x: 0, y: 0, width: hypot(to.x - from.x, to.y - from.y), height: weight)
        links[at].position = from
        links[at].setAffineTransform(CGAffineTransform(rotationAngle: atan2(to.y - from.y, to.x - from.x)))
    }

    func move(_ at: Int, to spot: CGPoint) {
        guard let map, spots.indices.contains(at) else { return }
        spots[at] = spot
        things[at].position = spot
        for line in map.linksOf[at] { lay(line) }
        if at == ringed { ring.position = spot }
        names.moved(at, in: self)
    }

    private func paint() {
        guard let map else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let quiet = NSColor(NativeAgentShell.tertiary).cgColor, full = NSColor(NativeAgentShell.text).cgColor
            var kinds: [String: CGColor] = [:]
            atOnce {
                for (at, dot) in things.enumerated() {
                    let kind = map.things[at].kind
                    let color = kinds[kind] ?? NSColor(KGGraphPalette.color(kind)).cgColor
                    kinds[kind] = color
                    dot.backgroundColor = color
                }
                for (at, line) in links.enumerated() { line.backgroundColor = frontLinks.contains(at) ? full : quiet }
                ring.borderColor = full
            }
        }
        names.paint(in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        names.forget()
        names.lay(in: self)
    }

    private var ringed: Int? { keyed ?? selected }
    var pointed: Int? { held ?? hovered ?? keyed }

    func stand() {
        guard let map else { return }
        var near: Set<Int> = [], lines: Set<Int> = [], recedes = false
        if let pointed {
            near = Set(map.near[pointed]).union([pointed])
            lines = Set(map.linksOf[pointed])
            recedes = true
        } else if let found {
            near = found
            lines = Set(found.flatMap { map.linksOf[$0] }.filter { found.contains(map.links[$0].from) && found.contains(map.links[$0].to) })
            recedes = true
        } else if let selected {
            near = Set(map.near[selected]).union([selected])
            lines = Set(map.linksOf[selected])
        }
        let crossed = lines.symmetricDifference(frontLinks)
        let changed = near.symmetricDifference(front)
        front = near
        frontLinks = lines
        atOnce {
            for at in changed { (near.contains(at) ? nearThings : farThings).addSublayer(things[at]) }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let quiet = NSColor(NativeAgentShell.tertiary).cgColor, full = NSColor(NativeAgentShell.text).cgColor
                for at in crossed {
                    (lines.contains(at) ? nearLinks : farLinks).addSublayer(links[at])
                    links[at].backgroundColor = lines.contains(at) ? full : quiet
                    lay(at)
                }
            }
            if let at = ringed, shown.indices.contains(at), shown[at] {
                let size = map.things[at].radius + 5
                ring.bounds = CGRect(x: 0, y: 0, width: size * 2, height: size * 2)
                ring.cornerRadius = size
                ring.borderWidth = 2 / names.zoom
                ring.position = spots[at]
                ring.isHidden = false
            } else { ring.isHidden = true }
        }
        let faded = Float(contrast ? FaceAttention.recedesClearly : FaceAttention.recedes)
        CATransaction.begin()
        CATransaction.setAnimationDuration(NativeAgentMotion.quickDuration)
        farThings.opacity = recedes ? faded : 1
        farLinks.opacity = recedes ? faded : 1
        names.recede(recedes, contrast: contrast)
        CATransaction.commit()
        names.choose(front: near, in: self)
    }

    override func setFrameSize(_ size: NSSize) {
        let was = bounds.size
        super.setFrameSize(size)
        guard was != size, size.width > 1, size.height > 1 else { return }
        if !fitted { return settleCamera() }
        look(camera)
    }

    private func settleCamera() {
        guard let map, !map.things.isEmpty else { return }
        fitted = true
        look(KGMapPlace.camera ?? around(Set(map.things.indices.filter { shown[$0] })) ?? camera)
        seek()
    }

    private func seek() {
        guard fitted, KGMapPlace.sought != opened, opened == nil || selected != nil else { return }
        if !offscreen { KGMapPlace.sought = opened }
        if let selected { reveal([selected]) }
    }

    func look(_ next: KGMapCamera) {
        camera = KGMapCamera(middle: next.middle, zoom: min(max(next.zoom, KGMapCamera.least), KGMapCamera.most))
        let origin = CGPoint(x: bounds.midX - camera.middle.x * camera.zoom, y: bounds.midY - camera.middle.y * camera.zoom)
        let stepped = names.zoom
        names.zoom = KGMapNames.step(camera.zoom)
        atOnce {
            world.setAffineTransform(CGAffineTransform(scaleX: camera.zoom, y: camera.zoom))
            world.position = origin
            names.layer.position = origin
            if stepped != names.zoom {
                for at in links.indices { lay(at) }
                ring.borderWidth = 2 / names.zoom
            }
        }
        if stepped != names.zoom { names.choose(front: front, in: self) } else { names.lay(in: self) }
        if offscreen { needsDisplay = true }
    }

    func ground(_ point: CGPoint) -> CGPoint {
        CGPoint(x: camera.middle.x + (point.x - bounds.midX) / camera.zoom, y: camera.middle.y + (point.y - bounds.midY) / camera.zoom)
    }

    func seen(_ at: Int) -> CGPoint {
        CGPoint(x: bounds.midX + (spots[at].x - camera.middle.x) * camera.zoom, y: bounds.midY + (spots[at].y - camera.middle.y) * camera.zoom)
    }

    private func sees(_ at: Int) -> Bool { bounds.insetBy(dx: 32, dy: 32).contains(seen(at)) }

    func around(_ group: Set<Int>) -> KGMapCamera? {
        let there = group.filter { shown[$0] }.map { spots[$0] }
        guard let first = there.first else { return nil }
        let box = there.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -48, dy: -48)
        return KGMapCamera(middle: CGPoint(x: box.midX, y: box.midY), zoom: min(bounds.width / box.width, bounds.height / box.height, 1.3))
    }

    private func reveal(_ group: Set<Int>) {
        guard fitted, !group.contains(where: { shown[$0] && sees($0) }), let next = around(group) else { return }
        travel(to: group.count == 1 ? KGMapCamera(middle: next.middle, zoom: max(camera.zoom, 0.6)) : next)
    }

    func showAll() {
        guard let map, let next = around(Set(map.things.indices)) else { return }
        travel(to: next)
    }

    func travel(to next: KGMapCamera) {
        guard !calm, !offscreen, window != nil else { look(next); return keepCamera() }
        glide = KGMapGlide(from: camera, to: next)
        run()
    }

    func keepCamera() { if !offscreen { KGMapPlace.keep(camera) } }

    func run() {
        guard link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let dt = min(max(link.timestamp - (last ?? link.timestamp - 1.0 / 60), 0), 1.0 / 20)
        last = link.timestamp
        if let next = glide?.step(dt) { look(next) } else if glide != nil {
            look(glide?.end ?? camera)
            glide = nil
            keepCamera()
        }
        if follow != nil {
            let moves = follow?.step(dt) ?? []
            atOnce { for (at, spot) in moves { move(at, to: spot) } }
            if follow?.rests == true, held == nil {
                settleDrag()
                names.choose(front: front, in: self)
            }
        }
        if glide == nil, follow?.rests ?? true { rest() }
    }

    func rest() {
        link?.invalidate()
        (link, last) = (nil, nil)
    }

    func settleDrag() {
        guard let map, let follow else { return }
        KGMapPlace.keep(Dictionary(follow.things.map { (map.things[$0].id, spots[$0]) }, uniquingKeysWith: { first, _ in first }))
        self.follow = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { leave() } else { names.forget(); names.lay(in: self) }
    }

    func leave() {
        rest()
        glide = nil
        settleDrag()
        (held, hovered, keyed, drag) = (nil, nil, nil, nil)
        if fitted { keepCamera() }
    }

    override func draw(_ dirty: NSRect) {
        guard offscreen, let map else { return }
        for (at, line) in map.links.enumerated() where !links[at].isHidden {
            let path = NSBezierPath()
            path.move(to: seen(line.from))
            path.line(to: seen(line.to))
            path.lineWidth = frontLinks.contains(at) ? 1.5 : 1
            NSColor(frontLinks.contains(at) ? NativeAgentShell.text : NativeAgentShell.tertiary).setStroke()
            path.stroke()
        }
        for (at, thing) in map.things.enumerated() where shown[at] {
            let middle = seen(at), radius = thing.radius * camera.zoom
            let fades = farThings.opacity < 1 && !front.contains(at)
            NSColor(KGGraphPalette.color(thing.kind)).withAlphaComponent(fades ? FaceAttention.recedes : 1).setFill()
            NSBezierPath(ovalIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)).fill()
        }
        names.draw(in: self)
    }
}
