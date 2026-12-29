#if os(macOS)
import AppKit
import CoreGraphics
import CoreText
import Foundation
// Blueprint: | `ReelSheets.swift` | `ReelSheets`: the still pictures and word cards of a playing film, each drawn at the film's own size when its place comes near and at most three held, so a longer film holds no more |

actor ReelSheets {
    enum Sheet: Hashable, Sendable {
        case still(URL, at: Double?, or: String)
        case card(String, note: String?)
    }

    private static let most = 3
    private let size: CGSize
    private var held: [(sheet: Sheet, drawing: Task<CGImage, any Error>)] = []

    init(size: CGSize) { self.size = size }

    func picture(_ sheet: Sheet) async throws -> CGImage {
        if let index = held.firstIndex(where: { $0.sheet == sheet }) {
            let one = held.remove(at: index)
            held.append(one)
            return try await one.drawing.value
        }
        let size = size, drawing = Task { try await Self.drawn(sheet, size) }
        held.append((sheet, drawing))
        if held.count > Self.most { held.removeFirst() }
        return try await drawing.value
    }

    @concurrent private static func drawn(_ sheet: Sheet, _ size: CGSize) async throws -> CGImage {
        switch sheet {
        case .card(let words, let note): return try card(words, note: note, size)
        case .still(let file, let moment, let words):
            let side = Int(max(size.width, size.height))
            do {
                guard let moment else { return try await Sight.first(of: file, side: side) }
                return try await Sight.look(file, at: moment, side: side).image
            } catch { return try card(words, note: "its take can\u{2019}t be drawn", size) }
        }
    }

    private static func card(_ words: String, note: String?, _ size: CGSize) throws -> CGImage {
        guard let context = Sight.canvas(size, white: 0.1) else { throw Sight.undrawn }
        let room = CGSize(width: size.width * 0.76, height: size.height * 0.7), short = min(size.width, size.height)
        func set(_ text: String, _ points: CGFloat, _ gray: CGFloat) -> (frame: CTFramesetter, size: CGSize) {
            let middle = NSMutableParagraphStyle()
            middle.alignment = .center
            let font = CTFontCreateUIFontForLanguage(.system, points, nil) ?? CTFontCreateWithName("Helvetica" as CFString, points, nil)
            let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font, .paragraphStyle: middle,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)]) as CFAttributedString)
            return (setter, CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                         CGSize(width: room.width, height: .greatestFiniteMagnitude), nil))
        }
        func draw(_ text: (frame: CTFramesetter, size: CGSize), top: CGFloat) {
            let place = CGRect(x: (size.width - room.width) / 2, y: top - text.size.height - 2, width: room.width, height: text.size.height + 2)
            unsafe CTFrameDraw(CTFramesetterCreateFrame(text.frame, CFRange(location: 0, length: 0), CGPath(rect: place, transform: nil), nil), context)
        }
        var points = short / 13, said = set(words.isEmpty ? "\u{2026}" : words, points, 0.95)
        while said.size.height > room.height, points > short / 40 {
            points *= 0.85
            said = set(words, points, 0.95)
        }
        draw(said, top: (size.height + said.size.height) / 2)
        if let note {
            let small = set(note.prefix(1).uppercased() + note.dropFirst(), short / 34, 0.6)
            draw(small, top: size.height * 0.11)
        }
        guard let image = context.makeImage() else { throw Sight.undrawn }
        return image
    }
}
#endif
