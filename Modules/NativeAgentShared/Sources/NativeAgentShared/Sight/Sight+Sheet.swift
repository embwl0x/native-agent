#if os(macOS)
import AppKit
import CoreGraphics
import CoreText
import Foundation
// Blueprint: | `Sight+Sheet.swift` | One sheet for pictures, pages and samples, with space under each cell for its own key even when the picture is missing |

extension Sight {
    public struct Sheet: Sendable {
        private let columns: Int
        private let comparing: Bool
        private let cell: CGSize
        private let whole: CGSize
        private let words: CGFloat
        private let gap: CGFloat
        public var cellSide: Int { Int(max(cell.width, cell.height).rounded(.up)) }

        public static func capacity(within limit: PictureLimit) -> Int {
            limit.fitted(width: 1800, height: 1392).width >= 1440 ? 24 : Sight.onSheet
        }

        public init(comparing count: Int, within limit: PictureLimit) throws {
            guard (1...Self.capacity(within: limit)).contains(count) else { throw Sight.undrawn }
            let columns = count > 18 ? 6 : Int(Double(count * 2).squareRoot())
            let rows = (count + columns - 1) / columns
            let pitch = min(640, 1_800 / columns)
            let fitted = limit.fitted(width: columns * pitch, height: rows * (pitch + 48))
            self.init(count: count, shape: CGSize(width: 1, height: 1), side: max(fitted.width, fitted.height), across: columns)
        }

        init(count: Int, shape: CGSize, side: Int, across: Int? = nil) {
            comparing = across != nil
            let words = CGFloat(max(20, side / 80)), gap = words / 2
            func room(_ columns: Int) -> (cell: CGSize, whole: CGSize) {
                let rows = CGFloat((count + columns - 1) / columns), across = CGFloat(columns)
                let wide = (CGFloat(side) - gap * (across + 1)) / across
                let tall = (CGFloat(side) - (words * 1.6 + gap) * rows - gap) / rows
                let scale = max(0, min(wide / shape.width, tall / shape.height)), cell = CGSize(width: shape.width * scale, height: shape.height * scale)
                return (cell, CGSize(width: (cell.width + gap) * across + gap, height: (cell.height + words * 1.6 + gap) * rows + gap))
            }
            let columns = across ?? (1...count).max { room($0).cell.width < room($1).cell.width } ?? 1
            let (cell, whole) = room(columns)
            (self.columns, self.cell, self.whole, self.words, self.gap) = (columns, cell, whole, words, gap)
        }

        public func draw(_ pictures: [CGImage?], labels: [String]) throws -> CGImage {
            try layout(pictures, labels: labels).image
        }

        public func layout(_ pictures: [CGImage?], labels: [String]) throws -> (image: CGImage, areas: [CGRect?]) {
            var areas: [CGRect?] = []
            guard pictures.count == labels.count, let context = Sight.canvas(whole, white: 0.12) else { throw Sight.undrawn }
            let font = CTFontCreateUIFontForLanguage(.system, words, nil) ?? CTFontCreateWithName("Helvetica" as CFString, words, nil)
            func line(_ text: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
            }
            let ellipsis = line("…")
            for (index, picture) in pictures.enumerated() {
                let left = gap + CGFloat(index % columns) * (cell.width + gap)
                let top = whole.height - gap - CGFloat(index / columns) * (cell.height + words * 1.6 + gap)
                if let picture {
                    let size = CGSize(width: picture.width, height: picture.height), scale = min(cell.width / size.width, cell.height / size.height)
                    let rect = CGRect(x: left + (cell.width - size.width * scale) / 2, y: top - size.height * scale,
                                      width: size.width * scale, height: size.height * scale)
                    context.draw(picture, in: rect)
                    let width = CGFloat(context.width), height = CGFloat(context.height)
                    areas.append(CGRect(x: rect.minX / width, y: 1 - rect.maxY / height, width: rect.width / width, height: rect.height / height))
                } else { areas.append(nil) }
                var name = line(labels[index])
                let width = CGFloat(CTLineGetTypographicBounds(name, nil, nil, nil))
                if comparing, width > cell.width {
                    guard let cut = CTLineCreateTruncatedLine(name, Double(cell.width), .middle, ellipsis) else { throw Sight.undrawn }
                    name = cut
                }
                context.textMatrix = CGAffineTransform(scaleX: comparing ? 1 : min(1, cell.width / max(1, width)), y: 1)
                context.textPosition = CGPoint(x: left, y: top - cell.height - words * 1.15)
                CTLineDraw(name, context)
            }
            guard let image = context.makeImage() else { throw Sight.undrawn }
            return (image, areas)
        }
    }
}
#endif
