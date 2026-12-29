import Foundation
import CoreGraphics
import PDFKit
import NativeAgentCore
// Blueprint: | `PDFPageScan.swift` | Uncovered picture regions read once at page detail, with embedded and recognized words compared in the same displayed coordinates |

struct PDFPageScan {
    private typealias Picture = PDFPictures.Picture
    private let page: PDFPage
    private let bounds: CGRect
    private let transform: CGAffineTransform
    private var glyphs: [CGRect] = []
    private var lines: [VisionTextBox] = []
    private var privateLines: [VisionRect] = []

    static func read(_ page: PDFPage, reader: VisionKitTextRecognizer?, allowVision: Bool) -> PDFPagesRead.Page? {
        let text = page.string ?? ""
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = PDFPagesRead.Page(words, source: words.isEmpty ? "no recognized text" : "embedded text")
        guard !Task.isCancelled else { return nil }
        guard let ref = page.pageRef else { result.gap = "page unavailable"; return result }
        let size = ref.getBoxRect(.cropBox).size
        let rotated = ref.rotationAngle % 180 != 0
        let bounds = CGRect(origin: .zero, size: rotated ? CGSize(width: size.height, height: size.width) : size)
        guard bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite else {
            result.gap = "invalid page bounds"
            return result
        }
        let transform = ref.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true)
        let placed = PDFPictures(ref, bounds: bounds, transform: transform)
        if placed.incomplete { result.gap = "incomplete picture layout" }
        var pictures = placed.pictures
        if pictures.isEmpty && words.isEmpty && !placed.incomplete {
            pictures = [Picture(rect: bounds, scale: 300 / 72)]
        }
        guard !Task.isCancelled else { return nil }
        guard !pictures.isEmpty else { return result }
        guard let reader else { result.gap = "pictures unread"; return result }
        var scan = PDFPageScan(page: page, bounds: bounds, transform: transform)
        if !words.isEmpty { scan.locate(text as NSString) }
        let regions = scan.regions(pictures)
        guard !regions.isEmpty else {
            if words.isEmpty { result.gap = "picture too small to read" }
            return result
        }
        guard !Task.isCancelled, allowVision || !words.isEmpty else { return nil }
        guard allowVision else {
            result.gap = [result.gap, "pictures unread, open this page alone"].compactMap { $0 }.joined(separator: ", ")
            result.picturesWait = true
            return result
        }
        result.usedVision = true
        scan.recognize(regions, reader: reader, result: &result)
        return result
    }

    private func box(_ rect: CGRect) -> VisionRect {
        VisionRect(x: rect.minX, y: bounds.height - rect.maxY, w: rect.width, h: rect.height)
    }

    private mutating func locate(_ text: NSString) {
        let count = min(page.numberOfCharacters, text.length, MacDocumentRead.maxAccumulatedChars)
        let hidden = Set(MacClipboardRead.redacted(MacDocumentRead.normalized(text as String)).redactedLines.map(\.line))
        var start = 0, line = 0
        while start < count && !Task.isCancelled {
            var end = 0, stop = 0
            unsafe text.getLineStart(nil, end: &end, contentsEnd: &stop, for: NSRange(location: start, length: 0))
            guard end > start else { break }
            var rect = CGRect.null
            for i in start..<min(count, stop) {
                if Task.isCancelled { return }
                let glyph = page.characterBounds(at: i).applying(transform).intersection(bounds)
                if glyph.isEmpty { continue }
                rect = rect.union(glyph)
                if let scalar = Unicode.Scalar(text.character(at: i)), !CharacterSet.whitespaces.contains(scalar) {
                    glyphs.append(glyph)
                }
            }
            line += 1
            if !rect.isEmpty {
                let words = text.substring(with: NSRange(location: start, length: stop - start))
                lines.append(VisionTextBox(text: words, rect: box(rect), confidence: 1, source: "embedded"))
                if hidden.contains(line) { privateLines.append(box(rect)) }
            }
            start = end
        }
    }

    private func exposed(_ rect: CGRect) -> CGRect {
        guard !glyphs.isEmpty else { return rect }
        let side = max(rect.width, rect.height)
        let step = max(min(8, side / 4), side / 128)
        guard step > 0, step.isFinite else { return rect }
        let columns = max(1, Int(ceil(rect.width / step)))
        let rows = max(1, Int(ceil(rect.height / step)))
        var covered = [Bool](repeating: false, count: columns * rows)
        for glyph in glyphs {
            let overlap = rect.intersection(glyph)
            if overlap.isEmpty { continue }
            let x = max(0, min(columns - 1, Int((overlap.midX - rect.minX) / step)))
            let y = max(0, min(rows - 1, Int((overlap.midY - rect.minY) / step)))
            covered[y * columns + x] = true
        }
        var open = CGRect.null
        for i in covered.indices where !covered[i] {
            open = open.union(CGRect(x: rect.minX + CGFloat(i % columns) * step,
                                     y: rect.minY + CGFloat(i / columns) * step, width: step, height: step))
        }
        return open.isNull ? .null : open.insetBy(dx: -step, dy: -step).intersection(rect)
    }

    private func regions(_ pictures: [Picture]) -> [Picture] {
        var joined: [Picture] = []
        for var picture in pictures {
            if Task.isCancelled { return [] }
            while let index = joined.firstIndex(where: { other in
                let union = picture.rect.union(other.rect)
                let area = picture.rect.width * picture.rect.height + other.rect.width * other.rect.height
                return picture.rect.insetBy(dx: -0.5, dy: -0.5).intersects(other.rect) && union.width * union.height <= area * 1.05
            }) {
                let other = joined.remove(at: index)
                picture.rect = picture.rect.union(other.rect)
                picture.scale = max(picture.scale, other.scale)
            }
            joined.append(picture)
        }
        if joined.count > 16 {
            let groups = Dictionary(grouping: joined) { picture in
                let x = min(3, Int(picture.rect.midX / bounds.width * 4))
                let y = min(3, Int(picture.rect.midY / bounds.height * 4))
                return y * 4 + x
            }
            joined = groups.values.map { group in
                group.reduce(Picture(rect: .null, scale: 0)) { a, b in
                    Picture(rect: a.rect.union(b.rect), scale: max(a.scale, b.scale))
                }
            }
        }
        var regions: [Picture] = []
        for var picture in joined {
            if Task.isCancelled { return [] }
            let area = picture.rect
            guard min(area.width, area.height) * picture.scale >= VisionTextLayer.smallestLinePixels else { continue }
            let open = exposed(area)
            guard !open.isEmpty else { continue }
            picture.rect = open
            picture.scale = min(max(2, picture.scale), 5120 / max(open.width, open.height))
            regions.append(picture)
        }
        return regions
    }

    private func recognize(_ regions: [Picture], reader: VisionKitTextRecognizer, result: inout PDFPagesRead.Page) {
        let pixels = regions.reduce(CGFloat.zero) { sum, region in
            sum + region.rect.width * region.scale * region.rect.height * region.scale
        }
        let fit = min(1, sqrt(16_000_000 / pixels))
        var recognized: [VisionTextBox] = []
        var failed = CGRect.null, uncertain = CGRect.null
        for region in regions {
            if Task.isCancelled { return }
            do {
                let boxes = try autoreleasepool {
                    try recognize(region.rect, scale: region.scale * fit, reader: reader)
                }
                let visible = boxes.filter { candidate in
                    !privateLines.contains { $0.intersection(candidate.rect).area > 0 }
                }
                if !hasRows(visible) { uncertain = uncertain.union(region.rect) }
                recognized += visible
            } catch {
                if Task.isCancelled { return }
                failed = failed.union(region.rect)
            }
        }
        guard !Task.isCancelled else { return }
        merge(VisionTextLayer.dedupe(recognized), into: &result)
        var gaps = [result.gap].compactMap { $0 }
        if !failed.isNull { gaps.append("OCR failed " + location(failed)) }
        if !uncertain.isNull { gaps.append("photo or scan? look " + location(uncertain)) }
        result.gap = gaps.isEmpty ? nil : gaps.joined(separator: ", ")
    }

    private func merge(_ recognized: [VisionTextBox], into result: inout PDFPagesRead.Page) {
        guard !recognized.isEmpty else { return }
        let seen = recognized.map(\.text).joined(separator: "\n")
        let hidden = Set(MacClipboardRead.redacted(seen).redactedLines.map(\.line))
        var fresh: [VisionTextBox] = []
        for (index, box) in recognized.enumerated() {
            if Task.isCancelled { return }
            if hidden.contains(index + 1) || hidden.contains(index + 2) || !lines.contains(where: { sameReading(box, $0) }) {
                fresh.append(box)
            }
        }
        guard !fresh.isEmpty else { return }
        result.source = result.text.isEmpty ? "Vision OCR" : "text + OCR"
        let embedded = lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if hidden.isEmpty, privateLines.isEmpty, embedded == result.text {
            let ordered = VisionRect.readingOrder(lines + fresh, rect: \.rect, tolerance: 1, geometryPrecedes: {
                $0.rect.geometryPrecedes($1.rect)
            }, finalPrecedes: { $0.source == $1.source ? $0.text < $1.text : $0.source < $1.source })
            result.text = ordered.map(\.text).joined(separator: "\n")
        } else {
            if !result.text.isEmpty { result.text += "\n" }
            result.text += fresh.map(\.text).joined(separator: "\n")
        }
    }

    private func sameReading(_ candidate: VisionTextBox, _ line: VisionTextBox) -> Bool {
        guard candidate.rect.coverage(by: line.rect) >= 0.5 || line.rect.coverage(by: candidate.rect) >= 0.5 else { return false }
        return candidate.text.split(whereSeparator: \.isWhitespace) == line.text.split(whereSeparator: \.isWhitespace)
    }

    private func hasRows(_ boxes: [VisionTextBox]) -> Bool {
        guard boxes.count >= 3, let first = boxes.min(by: { $0.rect.y < $1.rect.y }) else { return false }
        return boxes.contains { other in
            other.rect.centerY >= first.rect.maxY && other.rect.x < first.rect.maxX && other.rect.maxX > first.rect.x
        }
    }

    private func location(_ rect: CGRect) -> String {
        if rect == bounds { return "whole page" }
        let area = box(rect)
        let crop = [area.x / bounds.width, area.y / bounds.height, area.w / bounds.width, area.h / bounds.height]
        return "crop [" + crop.map { String(($0 * 1000).rounded() / 1000) }.joined(separator: ",") + "]"
    }

    private func recognize(_ rect: CGRect, scale: CGFloat, reader: VisionKitTextRecognizer) throws -> [VisionTextBox] {
        try Task.checkCancellation()
        guard scale.isFinite, scale > 0,
              let width = Int(exactly: ceil(rect.width * scale)), let height = Int(exactly: ceil(rect.height * scale)),
              width > 0, height > 0,
              let context = unsafe CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw MacDocumentRead.ExtractionFailure.unreadableDocument }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        page.draw(with: .cropBox, to: context)
        try Task.checkCancellation()
        guard let image = context.makeImage() else { throw MacDocumentRead.ExtractionFailure.unreadableDocument }
        let top = bounds.height - rect.minY - CGFloat(height) / scale
        return try reader.recognizeText(in: image, region: nil).map { line in
            let r = line.rect
            let placed = VisionRect(x: rect.minX + r.x / scale, y: top + r.y / scale, w: r.w / scale, h: r.h / scale)
            return VisionTextBox(text: line.text, rect: placed, confidence: line.confidence, source: "page")
        }
    }
}
