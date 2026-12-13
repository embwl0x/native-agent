import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `FaceCanvasText.swift` | A canvas text measured in its own font (size, weight, design, steady digits, tracking) in canvas units: the lines a text with lines above 1 breaks into within its width (its own line breaks kept, each line at the last space that fits, else mid-word, the last line holding the rest of its own paragraph, marked with an ellipsis when later paragraphs do not fit, to be cut where it is drawn) and the pitch between them (its font's line times its leading), measured once where the canvas is laid out at the width it is drawn, and its widest line, which bounds the target of a text that asks |

enum FaceCanvasText {
    #if os(macOS)
    typealias Face = NSFont
    typealias Design = NSFontDescriptor.SystemDesign
    #else
    typealias Face = UIFont
    typealias Design = UIFontDescriptor.SystemDesign
    #endif

    struct Wrap {
        let lines: [String]
        let pitch: Double
    }

    static func wrap(_ item: PartFace.Canvas.Item) -> Wrap? {
        guard item.kind == "text", let limit = item.lines, limit > 1, let words = item.text, let width = item.width, width > 0 else { return nil }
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

    static func widest(_ item: PartFace.Canvas.Item) -> Double {
        let face = font(item)
        return (item.text ?? "").split(whereSeparator: \.isNewline).map { measure($0, face, item) }.max() ?? 0
    }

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
