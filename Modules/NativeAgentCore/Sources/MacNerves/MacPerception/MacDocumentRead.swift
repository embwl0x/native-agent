import CoreFoundation
import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import PersistenceCore
import DeskCore
import PDFKit
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon
// Blueprint: | `MacDocumentRead.swift` | `MacDocumentRead`: Bounded extraction and accumulation, which keeps every PDF page in order, even without words; a frame knows whether its rows moved since the one before, and one that did not adds nothing twice |

public enum MacDocumentRead {

    public static let maxFrames = 40
    public static let maxAccumulatedChars = 400_000
    public static let maxNodesPerFrame = 3_000
    public static let maxDepthPerFrame = 30
    public static let maxCharsPerNode = 40_000
    public static let maxFileBytes = 32 * 1024 * 1024
    public static let maxPDFPages = 400
    public static let scrollOverlapFraction = 0.15
    public static let minScrollOverlapPoints = 40.0
    public static let maxScrollOverlapPoints = 200.0

    public static let axMessagingTimeoutSeconds: Float = 2.0
    public static let deadlineSeconds: Double = 20.0
    public static let timedOutReason = "read_timed_out"
    public static let deadlineTruncationReason = "deadline"

    public static let textRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXTextArea", "AXTextField",
        "AXLink", "AXParagraph", "AXCell", "AXListMarker",
    ]

    public static var secureFieldRoles: Set<String> { MacActClosedLoop.secureFieldRoles }


    public enum DocumentKind: Sendable, Equatable {
        case pdf
        case word
        case text
        case unsupported(String)
    }

    public static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "csv", "tsv", "log",
        "json", "yaml", "yml", "toml", "xml", "html", "htm", "swift", "py",
        "js", "ts", "c", "h", "cpp", "hpp", "m", "mm", "sh", "rb", "go",
        "rs", "java", "kt", "sql", "ini", "conf", "cfg", "plist", "srt",
    ]

    public static func kind(forPath path: String) -> DocumentKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if documentKinds[ext] == .pdf { return .pdf }
        if textExtensions.contains(ext) { return .text }
        return .unsupported(ext.isEmpty ? "no extension" : ext)
    }


    fileprivate struct LineAnchor: Sendable, Equatable {
        let element: MacAXElementRef?
        let indexInElement: Int
        let y: Double?
        let readable: Bool
    }

    public struct Frame: Sendable, Equatable {
        public let lines: [String]
        public let truncated: Bool
        public let wholeText: Bool
        public let secureNodes: Int
        public let didRedact: Bool
        fileprivate var anchors: [LineAnchor] = []

        public init(lines: [String], truncated: Bool, secureNodes: Int, didRedact: Bool = false, wholeText: Bool = false) {
            self.lines = lines
            self.truncated = truncated
            self.wholeText = wholeText
            self.secureNodes = secureNodes
            self.didRedact = didRedact
        }

        func rowsMoved(since previous: Frame) -> Bool {
            !lines.isEmpty && (lines != previous.lines || zip(anchors, previous.anchors).contains { $0.y != $1.y })
        }

        func emptyReadFailure(timedOutApp: String?) -> (code: String, words: String) {
            if secureNodes > 0 { return ("secure_content", MacDocumentRead.secureContentWords) }
            if let timedOutApp { return (MacDocumentRead.timedOutReason, MacDocumentRead.timedOutWords(app: timedOutApp)) }
            if truncated { return ("document_frame_incomplete", "The window read was incomplete. No text was recovered from this frame.") }
            return ("no_readable_text", MacDocumentRead.emptyScreenWords)
        }
    }

    public static func frameLines(
        source: any MacAXElementSource,
        root: MacAXElementRef,
        characterLimit: Int = maxAccumulatedChars,
        context: MacOperationContext, shouldStop: () -> Bool = { Task.isCancelled }) -> Frame {
        var lines: [String] = []
        var anchors: [LineAnchor] = []
        var wholeText = true
        var secure = Set<Int>()
        let snapshot = MacAccessibilityReader.walk(source: source, root: root, limits: .document, read: { ref, context in
                guard let a = source.attributes(of: ref, context: context) else { return nil }
                if MacActClosedLoop.isSecureField(role: a.role, subrole: a.subrole) {
                    secure.insert(ref.id)
                }
                return a
            }, deadline: .distantFuture, descendInto: { !secure.contains($0.id) }, context: context, shouldStop: shouldStop)
        let collected = snapshot.nodes.filter { node in
            node.element.map { secure.contains($0.id) } != true
        }.map { node in
            MacAXNode(attributes: node.attributes,
                path: node.path.isEmpty && node.attributes.role == "AXWindow" ? [] : [0] + node.path, element: node.element)
        }
        var truncated = snapshot.truncated
        let secretContext = MacScreenViewTextRedaction.nodeSecretContext(collected)
        let limit = max(0, min(characterLimit, maxAccumulatedChars))
        var characters = 0
        var didRedact = false
        collection: for node in collected where textRoles.contains(node.attributes.role) {
            let a = node.attributes
            let editorValue = a.role == "AXTextArea" && a.value?.isEmpty == false
            guard let raw = editorValue ? a.value : a.value.trimmedNonEmpty ?? a.title.trimmedNonEmpty else { continue }
            let withheld = MacScreenViewTextRedaction.withholdsValue(a)
            let nodeTruncated = raw.count > maxCharsPerNode
            if nodeTruncated { truncated = true }
            let rawLines = raw.prefix(maxCharsPerNode).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (index, original) in rawLines.enumerated() {
                let line = original.trimmingCharacters(in: .whitespaces)
                guard editorValue || !line.isEmpty else { continue }
                let redacted: JSONValue
                if withheld {
                    redacted = MacScreenViewTextRedaction.redactedText(line, reason: "secure_field")
                } else {
                    redacted = MacScreenViewTextRedaction.redactedLegendString(
                        line, valueChars: maxCharsPerNode, under: a.value == nil ? nil : a.title,
                        caption: secretContext.caption(for: line, of: node)
                    )
                }
                let text: String
                if case .string(let safe) = redacted {
                    text = editorValue ? String(original) : safe
                } else {
                    didRedact = true
                    let reason: String
                    if case .object(let object) = redacted,
                       case .string(let value)? = object["reason"] { reason = value }
                    else { reason = "secret" }
                    text = "[redacted: \(reason)]"
                }
                let remaining = limit - characters - (lines.isEmpty ? 0 : 1)
                guard remaining > 0 || (remaining == 0 && text.isEmpty) else { truncated = true; break collection }
                let kept = String(text.prefix(remaining))
                characters += kept.count + (lines.isEmpty ? 0 : 1)
                lines.append(kept)
                anchors.append(LineAnchor(element: node.element, indexInElement: index, y: a.frame?.y,
                                          readable: redacted.stringValue != nil && !kept.isEmpty && kept == text && !nodeTruncated))
                wholeText = wholeText && editorValue
                if kept.count < text.count { truncated = true; break collection }
            }
        }
        context.appCapture?.appendFrame(nodes: MacScreenViewTextRedaction.redactedNodesJSON(collected,
            valueChars: max(1, collected.reduce(0) { max($0, max($1.attributes.title?.count ?? 0, $1.attributes.value?.count ?? 0)) })),
            truncated: truncated)
        var frame = Frame(lines: lines, truncated: truncated, secureNodes: secure.count,
                          didRedact: didRedact, wholeText: wholeText && !lines.isEmpty && !truncated)
        frame.anchors = anchors
        return frame
    }


    public struct Accumulator: Sendable {
        public private(set) var lines: [String] = []
        public private(set) var sawGap = false
        public private(set) var characters = 0
        public private(set) var truncated = false
        private var previousFrame: Frame?

        public init() {}

        public var text: String { lines.joined(separator: "\n") }
        public var remainingCharacters: Int { max(0, maxAccumulatedChars - characters) }

        private mutating func append(_ fresh: ArraySlice<String>) {
            for line in fresh {
                let remaining = remainingCharacters - (lines.isEmpty ? 0 : 1)
                guard remaining > 0 || (remaining == 0 && line.isEmpty) else { truncated = true; break }
                let kept = String(line.prefix(remaining))
                characters += kept.count + (lines.isEmpty ? 0 : 1)
                lines.append(kept)
                if kept.count < line.count { truncated = true; break }
            }
        }

        public mutating func absorb(_ frame: Frame, source: any MacAXElementSource) {
            let previous = previousFrame
            previousFrame = frame
            guard let previous else { append(frame.lines[...]); return }

            func matches(_ old: Int, _ new: Int, moved: Bool) -> Bool {
                guard previous.anchors.indices.contains(old), frame.anchors.indices.contains(new) else { return false }
                let before = previous.anchors[old], after = frame.anchors[new]
                guard let oldY = before.y, let newY = after.y, oldY.isFinite, newY.isFinite,
                      moved ? newY < oldY : newY == oldY,
                      before.indexInElement == after.indexInElement,
                      let oldElement = before.element, let newElement = after.element,
                      source.sameElement(oldElement, newElement) else { return false }
                return previous.lines[old] == frame.lines[new]
            }

            let sharedLimit = min(previous.lines.count, frame.lines.count)
            var head = 0
            while head < sharedLimit, matches(head, head, moved: false) {
                head += 1
            }
            if !frame.lines.isEmpty, head == frame.lines.count, head == previous.lines.count { sawGap = true; return }
            var tail = 0
            let oldEnd = previous.lines.count, newEnd = frame.lines.count
            while tail < sharedLimit - head, matches(oldEnd - 1 - tail, newEnd - 1 - tail, moved: false) {
                tail += 1
            }
            let oldBodyEnd = oldEnd - tail
            let newBodyEnd = newEnd - tail
            let oldRows = Dictionary(grouping: head..<oldBodyEnd, by: { previous.lines[$0] })
            let newRows = Dictionary(grouping: head..<newBodyEnd, by: { frame.lines[$0] })
            for new in head..<newBodyEnd {
                let line = frame.lines[new]
                guard newRows[line]?.count == 1, let old = oldRows[line], old.count == 1,
                      matches(old[0], new, moved: true),
                      previous.anchors[old[0]].readable, frame.anchors[new].readable else { continue }

                let start = old[0] - (new - head)
                let count = oldBodyEnd - start
                if start >= head, count <= newBodyEnd - head,
                   (0..<count).allSatisfy({ matches(start + $0, head + $0, moved: true) }) {
                    characters -= lines.suffix(tail).reduce(0) { $0 + $1.count + 1 }
                    lines.removeLast(tail)
                    append(frame.lines[(head + count)...])
                    return
                }
                break
            }
            append(frame.lines[...])
            sawGap = true
        }
    }


    public static func scrollStepPoints(viewportHeight: Double) -> Int32 {
        let height = max(1, viewportHeight)
        let overlap = min(maxScrollOverlapPoints, max(minScrollOverlapPoints, height * scrollOverlapFraction))
        let step = max(40, height - overlap)
        return Int32(min(step, 4_000).rounded())
    }


    public struct Extracted: Sendable, Equatable {
        public let text: String
        public let pages: Int?
        public let truncated: Bool
        public let pagesWithoutText: [Int]
        let pageReadings: [PDFPagesRead.Page]
        let incompleteFromPage: Int?
        public let hasIncompletePageCoverage: Bool

        fileprivate init(text: String, pages: Int?, truncated: Bool = false, first: Int = 1,
                         pageReadings: [PDFPagesRead.Page] = []) {
            let next = first + pageReadings.count
            let remainder = pages.flatMap { next <= $0 ? next : nil }
            let incomplete = pageReadings.firstIndex { $0.gap != nil }.map { first + $0 }
            self.text = text
            self.pages = pages
            self.pageReadings = pageReadings
            pagesWithoutText = pageReadings.indices.filter { pageReadings[$0].text.isEmpty }.map { first + $0 }
            incompleteFromPage = incomplete ?? remainder
            hasIncompletePageCoverage = incompleteFromPage != nil
            self.truncated = truncated || hasIncompletePageCoverage || !pagesWithoutText.isEmpty
        }
    }

    public enum ExtractionFailure: String, Sendable, Equatable, Error {
        case fileTooLarge = "file_too_large"
        case unreadableDocument = "unreadable_document"
        case unreadableTextEncoding = "unreadable_text_encoding"
        case fileNotFound = "file_not_found"
        case encryptedDocument = "encrypted_document"
        case noTextInDocument = "no_text_in_document"
        case unsupportedType = "unsupported_document_type"
        case sensitivePath = "sensitive_path_denied"
    }

    public static func extract(
        data: Data,
        kind: DocumentKind,
        wholeText: Bool = false
    ) -> Result<Extracted, ExtractionFailure> {
        guard data.count <= maxFileBytes else { return .failure(.fileTooLarge) }
        switch kind {
        case .unsupported:
            return .failure(.unsupportedType)
        case .text:
            guard let decoded = decodeText(data) else { return .failure(.unreadableTextEncoding) }
            let cut = wholeText ? decoded : String(decoded.prefix(maxAccumulatedChars))
            guard !cut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.noTextInDocument)
            }
            return .success(Extracted(
                text: cut,
                pages: nil,
                truncated: cut.count < decoded.count
            ))
        case .pdf:
            return extractPDF(data)
        case .word:
            guard let document = try? unsafe NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                                         documentAttributes: nil) else { return .failure(.unreadableDocument) }
            let words = document.string.replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.noTextInDocument) }
            let cut = wholeText ? words : String(words.prefix(maxAccumulatedChars))
            return .success(Extracted(text: cut, pages: nil, truncated: cut.count < words.count))
        }
    }

    static func decodeText(_ data: Data) -> String? {
        let bom = Array(data.prefix(2))
        let decoded: String?
        if bom == [0xff, 0xfe] {
            decoded = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else if bom == [0xfe, 0xff] {
            decoded = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else {
            decoded = String(data: data, encoding: .utf8)
        }
        guard let decoded, !decoded.contains("\0") else { return nil }
        return decoded
    }

    static func extractPDF(_ data: Data, reader: VisionKitTextRecognizer? = nil, first: Int = 1, single: Bool = false,
                           version: String = "", pages: PDFPagesRead? = nil) -> Result<Extracted, ExtractionFailure> {
        guard let document = PDFDocument(data: data) else { return .failure(.unreadableDocument) }
        if document.isEncrypted && document.isLocked { return .failure(.encryptedDocument) }
        let total = document.pageCount
        guard total > 0, first > 0, first <= total else { return .failure(.unreadableDocument) }
        var readings: [PDFPagesRead.Page] = []
        var characters = 0, ocrPages = 0
        for index in (first - 1)..<min(total, first - 1 + (single ? 1 : maxPDFPages)) {
            if Task.isCancelled || characters >= maxAccumulatedChars { break }
            func read() -> PDFPagesRead.Page? {
                autoreleasepool {
                    guard let page = document.page(at: index) else {
                        return PDFPagesRead.Page("", source: "incomplete", gap: "page unavailable")
                    }
                    guard var result = PDFPageScan.read(page, reader: reader, allowVision: ocrPages < 8) else { return nil }
                    if result.text.count > maxAccumulatedChars {
                        result.text = String(result.text.prefix(maxAccumulatedChars))
                        result.gap = [result.gap, "text clipped"].compactMap { $0 }.joined(separator: ", ")
                    }
                    return result
                }
            }
            let page: PDFPagesRead.Page?
            if let pages, !version.isEmpty, reader != nil {
                page = pages.page(version: version, number: index + 1, read: read)
            } else {
                page = read()
            }
            guard let page, !Task.isCancelled else { break }
            if page.usedVision { ocrPages += 1 }
            let count = page.text.count
            if characters + count > maxAccumulatedChars { break }
            readings.append(page)
            characters += count + 2
        }
        let text = readings.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard reader != nil || !text.isEmpty else { return .failure(.noTextInDocument) }
        return .success(Extracted(text: text, pages: total, first: first, pageReadings: readings))
    }

    public static func words(for failure: ExtractionFailure, path: String) -> String {
        let name = (path as NSString).lastPathComponent
        switch failure {
        case .fileTooLarge:
            return "I can read up to \(maxFileBytes / (1024 * 1024)) MB at once. Try a smaller copy of “\(name)”."
        case .fileNotFound:
            return "I can’t find “\(name)”. Check where it’s saved."
        case .unreadableDocument:
            return "I can’t read “\(name)”. Check that it opens and try another copy."
        case .unreadableTextEncoding:
            return "I can’t read the text in “\(name)”. Try saving a copy as plain text."
        case .encryptedDocument:
            return "“\(name)” needs a password. Open it yourself and ask me to look at the screen."
        case .noTextInDocument:
            return "I found no readable text in “\(name)”. You can show me the page as a picture."
        case .unsupportedType:
            return "I can’t read “\(name)” as text. Try a PDF or plain text copy."
        case .sensitivePath:
            return "I can’t read “\(name)”. This location protects passwords, keys or other private data."
        }
    }

    public static let noWindowWords =
        "There is nothing in front of me right now — no window I can read."

    public static let secureContentWords =
        "What is in front of me is a secure field — a password box — and macOS does not publish "
        + "its contents to anything, including me. Nothing was read."

    public static let emptyScreenWords =
        "The window in front of me publishes no readable text. If it is a picture, a canvas or a "
        + "video, ask me to look at the screen instead — reading it would return nothing."

    static let pageWords =
        "This is all the page gives to read now, above and below what shows, without scrolling. Whether it has more, which some "
        + "pages load only as they are scrolled, is not known."

    public static let scrollUnavailableWords =
        "I can read what is on screen but I cannot scroll it, so this is only the first screenful."

    public static func timedOutWords(app: String) -> String {
        "\(app) stopped answering while I was reading it — I waited "
            + "\(Int(deadlineSeconds)) seconds and got nothing back, so I stopped rather than "
            + "hanging on it. Nothing was read and nothing was changed. It may be busy or beach-"
            + "balling; try again once it is responding."
    }

    public static func deadlineWords(app: String) -> String {
        "\(app) was answering too slowly to finish the document inside "
            + "\(Int(deadlineSeconds)) seconds, so this is what I had read when I stopped — the "
            + "beginning of it, not the whole thing. Ask again for more."
    }

}
