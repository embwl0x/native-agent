import AppKit
import ImageIO
import NativeAgentShared
import SwiftUI
import UniformTypeIdentifiers
// Blueprint: | `CanvasFile.swift` | A whiteboard, the table or a picture drawn whole on white paper, written as one PDF page or a PNG |

enum CanvasFile {
    private static let edge: CGFloat = 40
    private static let longest: CGFloat = 8_000

    @MainActor static func board(_ document: BoardDocument, cards: [String: PartFace.Value], table: Bool, title: String, png: Bool) throws -> Data {
        let geometry = BoardGeometry(cards: table ? cards : nil, textScale: 1)
        let drawn = document.elements.compactMap { geometry.elementFrame($0, in: document) }.reduce(CGRect.null) { $0.union($1) }
        guard !drawn.isNull, drawn.width.isFinite, drawn.height.isFinite else {
            throw MakeStudio.Refusal(reason: "nothing_on_it", message: "There is nothing on this board to draw. Nothing was written.")
        }
        let frame = drawn.insetBy(dx: -edge, dy: -edge)
        let fits = min(1, 14_400 / max(frame.width, frame.height))
        let size = CGSize(width: (frame.width * fits).rounded(.up), height: (frame.height * fits).rounded(.up))
        let camera = BoardCamera(offset: CGPoint(x: -frame.minX * fits, y: -frame.minY * fits), scale: fits)
        let renderer = ImageRenderer(content: Canvas { context, size in
            BoardPainter.paint(&context, palette: .paper, size: size, document: document, camera: camera, chosen: nil, joining: nil,
                               cards: cards, textScale: 1, table: table)
        }.frame(width: size.width, height: size.height).background(Color.white).environment(\.colorScheme, .light))
        if png {
            renderer.scale = min(2, longest / max(size.width, size.height))
            guard let image = renderer.cgImage else { throw undrawn }
            return try Self.png(image)
        }
        var made: Result<Data, any Error> = .failure(undrawn)
        renderer.render { size, draw in made = Result { try pdf(size, title: title, pages: 1) { _, context in draw(context) } } }
        return try made.get()
    }

    static func picture(_ file: URL, title: String, png: Bool) throws -> Data {
        guard let image = NSImage(data: try Data(contentsOf: file)), image.size.width > 0, image.size.height > 0 else { throw undrawn }
        if png {
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil), let raster = CGImageSourceCreateImageAtIndex(source, 0, nil) { return try Self.png(raster) }
            let scale = min(2, longest / max(image.size.width, image.size.height))
            var frame = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            guard let raster = unsafe image.cgImage(forProposedRect: &frame, context: nil, hints: nil) else { throw undrawn }
            return try Self.png(raster)
        }
        let fits = min(1, 14_400 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * fits, height: image.size.height * fits)
        return try pdf(size, title: title, pages: 1) { _, context in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func pdf(_ page: CGSize, title: String, pages: Int, draw: (Int, CGContext) -> Void) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = unsafe CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else { throw undrawn }
        for index in 0..<pages {
            context.beginPDFPage(nil)
            context.saveGState()
            draw(index, context)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { throw undrawn }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw undrawn }
        return data as Data
    }

    private static var undrawn: MakeStudio.Refusal {
        .init(reason: "not_drawn", message: "The piece could not be drawn, so nothing was written.")
    }
}
