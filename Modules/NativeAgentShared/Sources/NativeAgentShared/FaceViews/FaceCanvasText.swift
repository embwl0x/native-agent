import CoreGraphics
import Foundation
import Synchronization
#if os(macOS)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `FaceCanvasText.swift` | A canvas text kept no smaller than the system small size, or its own size if that is less, when the room scales its drawing down, measured in its own font (size, weight, design, steady digits, tracking) in canvas units: the lines a text with lines above 1 breaks into within its width (its own line breaks kept, each line at the last space that fits, else mid-word, the last line holding the rest of its own paragraph, marked with an ellipsis when later paragraphs do not fit, to be cut where it is drawn) and the pitch between them (its font's line times its leading), broken once for its words, type and width and kept; and where its lines stand, and the runs in them with a name of their own, which is what is touched |

enum FaceCanvasText {
    #if os(macOS)
    typealias Face = NSFont
    typealias Design = NSFontDescriptor.SystemDesign
    #else
    typealias Face = UIFont
    typealias Design = UIFontDescriptor.SystemDesign
    #endif

    static var minimum: Double { Double(Face.smallSystemFontSize) }

    static func sized(_ canvas: PartFace.Canvas, across room: Double) -> PartFace.Canvas {
        guard room > 0, room < canvas.width else { return canvas }
        let scale = room / canvas.width
        func size(_ item: PartFace.Canvas.Item, _ group: Double, _ bounds: CGRect) -> PartFace.Canvas.Item {
            var item = item
            if item.kind == "text", group > 0 {
                let authored = item.size ?? 13
                let floor = min(authored * group, minimum) / (group * scale)
                if authored < floor {
                    item.size = floor
                    if let x = item.x, !bounds.isNull {
                        let anchor = lead(item)
                        let left = anchor > 0 ? (x - Double(bounds.minX)) / anchor : Double.infinity
                        let right = anchor < 1 ? (Double(bounds.maxX) - x) / (1 - anchor) : Double.infinity
                        let available = min(left, right)
                        if available > 0 { item.width = min(item.width ?? available, available) }
                    }
                }
            }
            if let children = item.items {
                var inside = bounds.applying(item.inside.inverted())
                if let clip = item.clip { inside = inside.intersection(CGRect(x: clip.x, y: clip.y, width: clip.w, height: clip.h)) }
                item.items = children.map { size($0, group * (item.scale ?? 1), inside) }
            }
            return item
        }
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        return PartFace.Canvas(width: canvas.width, height: canvas.height, items: canvas.items.map { size($0, 1, bounds) }, stretch: canvas.stretch)
    }

    struct Wrap: Sendable {
        let lines: [String]
        let pitch: Double
    }

    private struct Key: Hashable, Sendable {
        let words: String
        let width: Double
        let lines: Int
        let size: Double?
        let weight: String?
        let design: String?
        let mono: Bool?
        let tracking: Double?
        let leading: Double?
    }

    private static let mostKept = 512
    private static let kept = Mutex<[Key: Wrap?]>([:])

    static func wrap(_ item: PartFace.Canvas.Item) -> Wrap? {
        guard item.kind == "text", let limit = item.lines, limit > 1, let words = item.text, let width = item.width, width > 0 else { return nil }
        let key = Key(words: words, width: width, lines: limit, size: item.size, weight: item.weight, design: item.design, mono: item.mono,
                      tracking: item.tracking, leading: item.leading)
        if let known = kept.withLock({ $0[key] }) { return known }
        let broken = Self.broken(words, to: width, limit, item)
        kept.withLock { kept in
            if kept.count >= mostKept { kept.removeAll() }
            kept.updateValue(broken, forKey: key)
        }
        return broken
    }

    private static func broken(_ words: String, to width: Double, _ limit: Int, _ item: PartFace.Canvas.Item) -> Wrap? {
        let face = font(item)
        func across(_ text: some StringProtocol) -> Double { measure(text, face, item) }
        let room = width + 0.5
        let paragraphs = words.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var lines: [String] = []
        for (index, paragraph) in paragraphs.enumerated() {
            var rest = Substring(paragraph)
            while lines.count < limit - 1, across(rest) > room {
                var cut: String.Index?
                for space in rest.indices where rest[space] == " " {
                    if across(rest[..<space]) <= room { cut = space } else { break }
                }
                if cut == nil {
                    var end = rest.startIndex
                    while rest.index(after: end) < rest.endIndex, across(rest[...end]) <= room { end = rest.index(after: end) }
                    cut = end > rest.startIndex ? end : rest.index(after: rest.startIndex)
                }
                guard let cut else { break }
                lines.append(rest[..<cut].trimmingCharacters(in: .whitespaces))
                rest = rest[cut...].drop { $0 == " " }
            }
            guard lines.count < limit - 1 else {
                lines.append(rest.trimmingCharacters(in: .whitespaces) + (index + 1 < paragraphs.count ? "\u{2026}" : ""))
                break
            }
            lines.append(String(rest).trimmingCharacters(in: .whitespaces))
        }
        guard lines.count > 1 else { return nil }
        return Wrap(lines: lines, pitch: pitch(item))
    }

    struct Line {
        let words: Substring
        let start: Int
        let ratio: Double
        let frame: CGRect
    }

    static func lines(_ item: PartFace.Canvas.Item) -> [Line] {
        guard let x = item.x, let y = item.y, let words = item.text, !words.isEmpty else { return [] }
        let face = font(item), size = item.size ?? 13, lead = Self.lead(item)
        let lines = words.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let pitch = lines.count > 1 ? Self.pitch(item) : 0
        return lines.enumerated().compactMap { index, line in
            guard !line.isEmpty else { return nil }
            let natural = measure(line, face, item)
            var ratio = 1.0
            if let width = item.width, width > 0, natural > width, item.fit == "shrink" {
                ratio = max(min(size, PartFace.Canvas.shrinkFloor) / size, width / natural)
            }
            let across = min(natural * ratio, item.width.flatMap { $0 > 0 ? $0 : nil } ?? .infinity), tall = size * ratio * 1.25
            return Line(words: line, start: words.utf16.distance(from: words.startIndex, to: line.startIndex), ratio: ratio,
                        frame: CGRect(x: x - across * lead, y: y + Double(index) * pitch - tall / 2, width: across, height: tall))
        }
    }

    static func names(_ item: PartFace.Canvas.Item) -> [(name: String, frames: [CGRect])] {
        guard item.kind == "text", let words = item.text else { return [] }
        let runs = PartFace.Named.runs(item.named, "text", in: words)
        guard !runs.isEmpty else { return [] }
        let face = font(item), lines = Self.lines(item)
        return runs.map { run in
            (name: run.about, frames: lines.compactMap { line in
                let text = String(line.words) as NSString
                let from = max(0, run.at - line.start), to = min(text.length, run.at + run.length - line.start)
                guard from < to else { return nil }
                let before = measure(text.substring(to: from), face, item) * line.ratio, through = measure(text.substring(to: to), face, item) * line.ratio
                let frame = CGRect(x: line.frame.minX + before, y: line.frame.minY, width: through - before, height: line.frame.height)
                    .intersection(line.frame)
                return frame.isNull || frame.width <= 0 ? nil : frame
            })
        }
    }

    static func lead(_ item: PartFace.Canvas.Item) -> Double { item.anchor == "middle" ? 0.5 : item.anchor == "end" ? 1 : 0 }

    private static func measure(_ text: some StringProtocol, _ face: Face, _ item: PartFace.Canvas.Item) -> Double {
        Double(NSAttributedString(string: String(text), attributes: [.font: face, .kern: item.tracking ?? 0]).size().width)
    }

    static func pitch(_ item: PartFace.Canvas.Item) -> Double {
        let face = font(item)
        #if os(macOS)
        let line = face.ascender - face.descender + face.leading
        #else
        let line = face.lineHeight
        #endif
        return Double(line.rounded(.up)) * (item.leading ?? 1)
    }

    private static func font(_ item: PartFace.Canvas.Item) -> Face {
        let size = CGFloat(item.size ?? 13)
        let weight: Face.Weight = switch item.weight {
        case "light": .light
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        case "heavy": .heavy
        default: .regular
        }
        if item.mono == true { return Face.monospacedDigitSystemFont(ofSize: size, weight: weight) }
        let base = Face.systemFont(ofSize: size, weight: weight)
        let design: Design? = switch item.design {
        case "rounded": .rounded
        case "mono": .monospaced
        case "serif": .serif
        default: nil
        }
        guard let design, let described = base.fontDescriptor.withDesign(design) else { return base }
        #if os(macOS)
        return Face(descriptor: described, size: size) ?? base
        #else
        return Face(descriptor: described, size: size)
        #endif
    }
}
