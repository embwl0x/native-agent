import AppKit
import NativeAgentShared
import QuartzCore
import SwiftUI
// Blueprint: | `KGMapNames.swift` | The names on the knowledge map, at one reading size whatever the zoom: which show is chosen once for a step of zoom, the pointed-at and the open always, then the found, then by how much each touches, and none over another (the open one's goes to the other side of its dot when the pointed-at one's is there); only those about to be seen have a layer |

@MainActor final class KGMapNames {
    let layer = CALayer()
    var zoom: CGFloat = 1
    private let far = CALayer(), near = CALayer()
    private var chosen: [Int] = []
    private var front: Set<Int> = []
    private var whole: Int?
    private var layers: [Int: CATextLayer] = [:]
    private var laid = CGRect.null

    init() {
        for part in [far, near] {
            part.allowsGroupOpacity = false
            layer.addSublayer(part)
        }
    }

    static func step(_ zoom: CGFloat) -> CGFloat { pow(2, (log2(zoom) * 4).rounded(.down) / 4) }

    func forget() {
        layers.values.forEach { $0.removeFromSuperlayer() }
        layers = [:]
        laid = .null
    }

    func recede(_ recedes: Bool, contrast: Bool) {
        far.opacity = recedes ? Float(contrast ? FaceAttention.recedesClearly : FaceAttention.wordsRecede) : 1
    }

    private func text(_ at: Int, in map: KGMap) -> String { at == whole ? String(map.things[at].name.prefix(80)) : map.things[at].short }

    private func box(_ at: Int, in surface: KGMapSurface, map: KGMap, zoom: CGFloat) -> CGRect {
        var own = under(at, in: surface, map: map, zoom: zoom)
        guard at == surface.selected, let pointed = surface.pointed, pointed != at else { return own }
        let other = under(pointed, in: surface, map: map, zoom: zoom)
        if own.insetBy(dx: -2, dy: -1).intersects(other) {
            own.origin.y = max((surface.spots[at].y + map.things[at].radius) * zoom, other.maxY) + 3
        }
        return own
    }

    private func under(_ at: Int, in surface: KGMapSurface, map: KGMap, zoom: CGFloat) -> CGRect {
        let thing = map.things[at], width = at == whole ? KGMap.width(text(at, in: map)) : thing.width
        return CGRect(x: surface.spots[at].x * zoom - width / 2, y: surface.spots[at].y * zoom - thing.radius * zoom - 3 - KGMap.nameHeight,
                      width: width, height: KGMap.nameHeight)
    }

    func choose(front near: Set<Int>, in surface: KGMapSurface) {
        guard let map = surface.map else { return }
        if whole != surface.pointed {
            for at in [whole, surface.pointed].compactMap({ $0 }) { layers.removeValue(forKey: at)?.removeFromSuperlayer() }
            whole = surface.pointed
        }
        front = near
        struct Cell: Hashable { let x: Int; let y: Int }
        var cells: [Cell: [CGRect]] = [:]
        var taken: Set<Int> = []
        chosen = []
        func add(_ at: Int, always: Bool = false) {
            guard surface.shown.indices.contains(at), surface.shown[at], !taken.contains(at) else { return }
            let frame = box(at, in: surface, map: map, zoom: zoom).insetBy(dx: -2, dy: -1)
            let over = (Int((frame.minX / 96).rounded(.down))...Int((frame.maxX / 96).rounded(.down))).flatMap { x in
                (Int((frame.minY / 32).rounded(.down))...Int((frame.maxY / 32).rounded(.down))).map { Cell(x: x, y: $0) }
            }
            guard always || !over.contains(where: { cells[$0]?.contains { $0.intersects(frame) } == true }) else { return }
            for cell in over { cells[cell, default: []].append(frame) }
            taken.insert(at)
            chosen.append(at)
        }
        if let pointed = surface.pointed { add(pointed, always: true) }
        if let selected = surface.selected { add(selected, always: true) }
        if let found = surface.found { for at in map.ranked where found.contains(at) { add(at) } }
        for at in map.ranked where near.contains(at) { add(at) }
        for (rank, at) in map.ranked.enumerated() where rank < 24 || map.things[at].radius * zoom >= 3.5 { add(at) }
        laid = .null
        lay(in: surface)
    }

    func lay(in surface: KGMapSurface) {
        guard let map = surface.map, surface.bounds.width > 1 else { return }
        let origin = layer.position
        let seen = surface.bounds.offsetBy(dx: -origin.x, dy: -origin.y)
        let zoom = surface.camera.zoom
        if laid.contains(seen), placed == zoom { return }
        placed = zoom
        laid = seen.insetBy(dx: -seen.width / 2, dy: -seen.height / 2)
        surface.atOnce {
            var standing: Set<Int> = []
            for at in chosen {
                let frame = box(at, in: surface, map: map, zoom: zoom)
                guard laid.intersects(frame) else { continue }
                standing.insert(at)
                let text = layers[at] ?? made(self.text(at, in: map), in: surface)
                layers[at] = text
                text.frame = frame
                let home = front.contains(at) ? near : far
                if text.superlayer !== home { home.addSublayer(text) }
            }
            for at in Array(layers.keys) where !standing.contains(at) { layers.removeValue(forKey: at)?.removeFromSuperlayer() }
        }
    }

    private var placed: CGFloat = 0

    func moved(_ at: Int, in surface: KGMapSurface) {
        guard let map = surface.map else { return }
        for at in at == surface.pointed ? [at, surface.selected].compactMap({ $0 }) : [at] {
            layers[at]?.frame = box(at, in: surface, map: map, zoom: surface.camera.zoom)
        }
    }

    private func made(_ words: String, in surface: KGMapSurface) -> CATextLayer {
        let text = CATextLayer()
        text.string = words
        text.font = KGMap.font()
        text.fontSize = KGMap.font().pointSize
        text.alignmentMode = .center
        text.truncationMode = .end
        text.contentsScale = surface.window?.backingScaleFactor ?? 2
        text.foregroundColor = ink(in: surface)
        return text
    }

    private func ink(in surface: KGMapSurface) -> CGColor {
        var color = NSColor.labelColor.cgColor
        surface.effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor(NativeAgentShell.text).cgColor }
        return color
    }

    func paint(in surface: KGMapSurface) {
        let color = ink(in: surface)
        surface.atOnce { for text in layers.values { text.foregroundColor = color } }
    }

    func draw(in surface: KGMapSurface) {
        guard let map = surface.map else { return }
        let origin = layer.position, middle = NSMutableParagraphStyle()
        middle.alignment = .center
        for at in chosen {
            let frame = box(at, in: surface, map: map, zoom: surface.camera.zoom).offsetBy(dx: origin.x, dy: origin.y)
            guard surface.bounds.intersects(frame) else { continue }
            let color = NSColor(NativeAgentShell.text).withAlphaComponent(front.contains(at) || far.opacity == 1 ? 1 : FaceAttention.wordsRecede)
            (text(at, in: map) as NSString).draw(in: frame, withAttributes: [.font: KGMap.font(), .foregroundColor: color, .paragraphStyle: middle])
        }
    }
}
