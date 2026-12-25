import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `DocumentFile.swift` | A document leaving Make with its pictures, on the region's paper: as a Word file (`WordFile`) or as numbered pages of PDF |

struct DocumentFile {
    static let margin: CGFloat = 64
    static let small: CGFloat = 9

    private let words: NSAttributedString
    private let paper = PaperSize.ours

    @concurrent static func written(_ text: String, markdown: Bool, title: String, word: Bool, unbound: Bool, find: @Sendable (String) -> URL?) async throws -> (data: Data, left: [String]) {
        var pictures: [String: DocumentPicture] = [:]
        var left: [String] = []
        for (index, address) in (markdown ? DocumentPicture.addresses(text) : []).enumerated() {
            try Task.checkCancellation()
            if let picture = try await DocumentPicture.read(address, find: find) { pictures[address] = picture }
            else { left.append(DocumentPicture.omission(address, index: index, unbound: unbound)) }
        }
        let document = try DocumentFile(text, markdown: markdown, pictures: pictures)
        return (word ? document.docx(title: title) : try document.pdf(title: title), left)
    }

    private init(_ text: String, markdown: Bool, pictures: [String: DocumentPicture]) throws {
        let room = CGSize(width: paper.width - Self.margin * 2, height: paper.height - Self.margin * 2 - 40)
        words = try DocumentWords(pictures: pictures, room: room).whole(text, markdown: markdown)
    }

    private func docx(title: String) -> Data { WordFile(paper: paper, margin: Self.margin).written(words, title: title) }

    private func pdf(title: String) throws -> Data {
        let storage = NSTextStorage(attributedString: words), layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let area = CGSize(width: paper.width - Self.margin * 2, height: paper.height - Self.margin * 2)
        var pages: [NSRange] = [], next = 0
        repeat {
            let container = NSTextContainer(size: area)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            layout.ensureLayout(for: container)
            let range = layout.glyphRange(for: container)
            guard range.length > 0 || layout.numberOfGlyphs == 0 else {
                throw MakeStudio.Refusal(reason: "page_does_not_hold_it", message: "Part of this document does not fit on a page, so no PDF was written.")
            }
            pages.append(range)
            next = NSMaxRange(range)
        } while next < layout.numberOfGlyphs
        return try CanvasFile.pdf(paper, title: title, pages: pages.count) { index, context in
            context.translateBy(x: 0, y: paper.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let start = CGPoint(x: Self.margin, y: Self.margin)
            layout.drawBackground(forGlyphRange: pages[index], at: start)
            layout.drawGlyphs(forGlyphRange: pages[index], at: start)
            guard pages.count > 1 else { return }
            let number = NSAttributedString(string: String(index + 1), attributes: [
                .font: NSFont(name: DocumentWords.face, size: Self.small) ?? .systemFont(ofSize: Self.small), .foregroundColor: NSColor.gray])
            number.draw(at: CGPoint(x: (paper.width - number.size().width) / 2, y: paper.height - Self.margin / 2 - Self.small))
        }
    }
}
