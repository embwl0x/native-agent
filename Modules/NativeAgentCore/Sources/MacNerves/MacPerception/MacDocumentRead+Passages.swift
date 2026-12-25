import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `MacDocumentRead+Passages.swift` | Versioned, redacted PDF pages, Word paragraphs and text lines shared by search, page reads and chat, with unread places and the next page |

extension MacDocumentRead {
    package struct Passages: Sendable {
        package struct Passage: Sendable {
            package let place: Int
            package let text: String
        }

        package let version: String
        package let unit: String
        package let total: Int
        package let parts: [Passage]
        package let unread: [Int]
        package let next: Int?
        package let hidden: Set<Int>
        let readings: [String]
        var gaps: [Int: String] = [:]
        var waiting: Set<Int> = []

        package var coverage: String {
            if parts.isEmpty, !unread.isEmpty { return "unread" }
            var words = "\(unit) \(parts.first?.place ?? 0)–\(parts.last?.place ?? 0) of \(total)"
            if !unread.isEmpty {
                words += ", unread \(unread.prefix(12).map(String.init).joined(separator: ","))"
                if unread.count > 12 { words += " and \(unread.count - 12) more" }
            }
            if let page = gaps.keys.min(), let gap = gaps[page] {
                words += ", p\(page) " + gap
            }
            if let next { words += ", start_line \(next)" }
            if !hidden.isEmpty { words += ", redacted" }
            return words
        }
    }

    static let documentKinds: [String: DocumentKind] = ["docx": .word, "pdf": .pdf]

    package static func fileKind(_ path: String) -> DocumentKind {
        documentKinds[(path as NSString).pathExtension.lowercased()] ?? kind(forPath: path)
    }

    package static func disabled(_ kind: DocumentKind, root: URL) throws -> (code: String, words: String)? {
        guard kind == .pdf || kind == .word else { return nil }
        let policy = try TrustCenter(dataRoot: root).loadMultimodalPolicyChecked()
        if kind == .pdf, !policy.file_ingestion_pdf { return ("pdf_reading_disabled", "Read PDFs is off in Settings.") }
        if kind == .word, !policy.file_ingestion_docx { return ("word_reading_disabled", "Reading Word files is off in Trust.") }
        return nil
    }

    static func normalized(_ words: String) -> String {
        words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    package static func passages(_ data: Data, kind: DocumentKind, version: String, first: Int = 1, single: Bool = false,
                                 reader: VisionKitTextRecognizer, turn: Turn?) throws -> Passages {
        try Task.checkCancellation()
        let extraction = kind == .pdf ? extractPDF(data, reader: reader, first: first, single: single,
            version: version, pages: turn?[PDFPagesRead.self])
            : extract(data: data, kind: kind, wholeText: true)
        try Task.checkCancellation()
        if kind == .word, case .failure(.noTextInDocument) = extraction {
            return Passages(version: version, unit: "document", total: 1, parts: [], unread: [1], next: nil, hidden: [], readings: [])
        }
        let document = try extraction.get()
        var hidden = Set<Int>(), unread: [Int] = [], parts: [Passages.Passage] = []
        if let total = document.pages {
            var gaps: [Int: String] = [:], waiting = Set<Int>()
            for (index, reading) in document.pageReadings.enumerated() {
                let page = first + index
                let safe = MacClipboardRead.redacted(normalized(reading.text))
                if safe.didRedact { hidden.insert(page) }
                if reading.gap != nil || reading.text.isEmpty { unread.append(page) }
                gaps[page] = reading.gap
                if reading.picturesWait { waiting.insert(page) }
                parts.append(.init(place: page, text: safe.text))
            }
            let next = first + parts.count
            return Passages(version: version, unit: "page", total: total, parts: parts, unread: unread,
                next: !single && next <= total ? next : nil, hidden: hidden, readings: document.pageReadings.map(\.source), gaps: gaps, waiting: waiting)
        }
        let safe = MacClipboardRead.redacted(normalized(document.text))
        hidden = Set(safe.redactedLines.map(\.line))
        let lines = safe.text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where index + 1 >= first {
            parts.append(.init(place: index + 1, text: line))
        }
        return Passages(version: version, unit: kind == .word ? "paragraph" : "line", total: lines.count,
            parts: parts, unread: [], next: nil, hidden: hidden, readings: [])
    }
}
