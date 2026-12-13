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
// Blueprint: | `MacDocumentRead.swift` | `MacDocumentRead`: Bounded extraction, accumulation and observed scroll restoration |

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
        if ext == "pdf" { return .pdf }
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
            let nodeTruncated = raw.count > maxCharsPerNode
            if nodeTruncated { truncated = true }
            let enclosing = MacScreenViewTextRedaction.enclosingKinds(
                forNodeAt: a.frame, path: node.path, among: secretContext.enclosingCaptions
            )
            let rawLines = raw.prefix(maxCharsPerNode).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (index, original) in rawLines.enumerated() {
                let line = original.trimmingCharacters(in: .whitespaces)
                guard editorValue || !line.isEmpty else { continue }
                let redacted: JSONValue
                if a.value != nil, MacScreenViewBuilder.isSecretField(role: a.role, subrole: a.subrole, label: a.title) {
                    redacted = MacScreenViewTextRedaction.redactedText(line, reason: "secure_field")
                } else {
                    redacted = MacScreenViewTextRedaction.redactedNodeString(
                        line, valueChars: maxCharsPerNode, frame: a.frame,
                        under: a.value == nil ? nil : a.title, enclosing: enclosing, context: secretContext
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


    enum PDFPageReading: String, Sendable {
        case embeddedText = "embedded text"
        case visionOCR = "Vision OCR"
        case noRecognizedText = "no recognized text"
        case incomplete
    }

    public struct Extracted: Sendable, Equatable {
        public let text: String
        public let pages: Int?
        public let truncated: Bool
        public let pagesWithoutText: [Int]
        let pageReadings: [PDFPageReading]
        let incompleteFromPage: Int?
        public let hasIncompletePageCoverage: Bool

        fileprivate init(text: String, pages: Int?, truncated: Bool = false, pagesWithoutText: [Int] = [], pageReadings: [PDFPageReading] = []) {
            let incompleteFromPage = pages.flatMap { pageReadings.count < $0 ? pageReadings.count + 1 : nil }
            let hasIncompletePageCoverage = incompleteFromPage != nil || pageReadings.contains(.incomplete)
            self.text = text
            self.pages = pages
            self.truncated = truncated || hasIncompletePageCoverage || !pagesWithoutText.isEmpty
            self.pagesWithoutText = pagesWithoutText
            self.pageReadings = pageReadings
            self.incompleteFromPage = incompleteFromPage
            self.hasIncompletePageCoverage = hasIncompletePageCoverage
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
        emptyPageOCR: VisionKitTextRecognizer? = nil,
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
            return extractPDF(data, emptyPageOCR: emptyPageOCR)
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

    static func extractPDF(_ data: Data, emptyPageOCR: VisionKitTextRecognizer?) -> Result<Extracted, ExtractionFailure> {
        guard let document = PDFDocument(data: data) else {
            return .failure(.unreadableDocument)
        }
        if document.isEncrypted && document.isLocked {
            return .failure(.encryptedDocument)
        }
        let total = document.pageCount
        guard total > 0 else { return .failure(.unreadableDocument) }
        var pieces: [String] = []
        var characters = 0
        var pagesWithoutText: [Int] = []
        var readings: [PDFPageReading] = []
        var ocrPages = 0
        for index in 0..<min(total, maxPDFPages) {
            if emptyPageOCR != nil && Task.isCancelled { break }
            if emptyPageOCR != nil && characters + 2 >= maxAccumulatedChars { break }
            let page = document.page(at: index)
            var trimmed = page?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var reading: PDFPageReading = trimmed.isEmpty ? .incomplete : .embeddedText
            if let emptyPageOCR {
                if trimmed.isEmpty, let page, ocrPages < 8 {
                    ocrPages += 1
                    do {
                        if let result = try recognizePage(page, using: emptyPageOCR) {
                            trimmed = result.boxes.map(\.text).joined(separator: "\n")
                            if result.tileFailures == 0 { reading = trimmed.isEmpty ? .noRecognizedText : .visionOCR }
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }
                }
                if !pieces.isEmpty && !trimmed.isEmpty { characters += 2 }
            }
            let exceedsLimit = characters + trimmed.count > maxAccumulatedChars
            readings.append(exceedsLimit ? .incomplete : reading)
            guard !trimmed.isEmpty else {
                pagesWithoutText.append(index + 1)
                continue
            }
            if exceedsLimit {
                pieces.append(String(trimmed.prefix(max(0, maxAccumulatedChars - characters))))
                break
            }
            pieces.append(trimmed)
            characters += trimmed.count
        }
        let joined = pieces.joined(separator: "\n\n")
        guard emptyPageOCR != nil || !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.noTextInDocument)
        }
        return .success(Extracted(text: joined, pages: total, pagesWithoutText: pagesWithoutText, pageReadings: readings))
    }

    private static func recognizePage(_ page: PDFPage, using recognizer: VisionKitTextRecognizer) throws -> VisionTextLayerResult? {
        try Task.checkCancellation()
        let bounds = page.bounds(for: .cropBox)
        let side = 1536
        let scale = CGFloat(side) / max(bounds.width, bounds.height)
        guard bounds.width > 0, bounds.height > 0, scale.isFinite, scale > 0,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { return nil }
        return try VisionTextLayer.recognize(image: image, using: recognizer)
    }


    public static func words(for failure: ExtractionFailure, path: String) -> String {
        let name = (path as NSString).lastPathComponent
        switch failure {
        case .fileTooLarge:
            return "\"\(name)\" is larger than \(maxFileBytes / (1024 * 1024)) MB, "
                + "which is more than I will read in one go."
        case .fileNotFound:
            return "There is no file at \(path). Check the exact path (list the folder with files.list); nothing was read."
        case .unreadableDocument:
            return "I can open \"\(name)\" but I cannot make text out of it — "
                + "it is damaged or it is not the kind of file its name claims."
        case .unreadableTextEncoding:
            return "The bytes read from \"\(name)\" are not valid UTF-8 or BOM-marked UTF-16 text without NUL characters. "
                + "No text was returned. The encoding may be unsupported, the bytes damaged, or the read limit may split a character."
        case .encryptedDocument:
            return "\"\(name)\" is password-protected, so I cannot read it. "
                + "Open it yourself and I will read what is on screen."
        case .noTextInDocument:
            return "\"\(name)\" has no text layer — it is pictures of pages, not characters. "
                + "I would have to look at it rather than read it; ask me to look at the screen instead."
        case .unsupportedType:
            return "\"\(name)\" is not a document I can read as text. "
                + "I read PDFs and plain-text files; for anything else, ask me to look at the screen."
        case .sensitivePath:
            return "\"\(name)\" is behind the fence I do not read across — keys, credentials and "
                + "the system's own private stores. That is not something a document read gets around."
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

final class MacDocumentScrollRestoration: @unchecked Sendable {
    private let owner: AXUIElement
    private let scrollbar: AXUIElement
    private let value: NSNumber
    private let barAttribute: String
    let startedBelowBeginning: Bool?

    private init(owner: AXUIElement, scrollbar: AXUIElement, value: NSNumber, barAttribute: String, minimum: Double?) {
        self.owner = owner
        self.scrollbar = scrollbar
        self.value = value
        self.barAttribute = barAttribute
        self.startedBelowBeginning = minimum.flatMap { $0.isFinite && $0 <= value.doubleValue ? value.doubleValue > $0 : nil }
    }

    static func capture(source: any MacAXElementSource, container: MacAXElementRef, context: MacOperationContext) -> MacDocumentScrollRestoration? {
        guard let source = source as? SystemMacAXElementSource, let element = source.element(container) else { return nil }
        return capture(source: source, element: element, horizontal: false, needsRestore: true, context: context)
    }

    static func capture(source: SystemMacAXElementSource, element: AXUIElement, horizontal: Bool,
                        needsRestore: Bool, context: MacOperationContext) -> MacDocumentScrollRestoration? {
        let attribute = horizontal ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute
        var candidate: AXUIElement? = element
        for _ in 0..<32 {
            guard let node = candidate else { return nil }
            _ = source.prepareForRead(node)
            if let bar = MacAXAttributeRead.copyElement(node, attribute, context: context) {
                let bar = source.prepareForRead(bar)
                if needsRestore {
                    var settable = DarwinBoolean(false)
                    guard AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success,
                          settable.boolValue else { return nil }
                }
                guard let value = MacAXAttributeRead.copyRaw(bar, kAXValueAttribute, context: context) as? NSNumber,
                      value.doubleValue.isFinite else { return nil }
                let minimum = needsRestore ? MacAXAttributeRead.copyRaw(bar, kAXMinValueAttribute, context: context) as? NSNumber : nil
                return MacDocumentScrollRestoration(owner: node, scrollbar: bar, value: value, barAttribute: attribute,
                                                    minimum: minimum?.doubleValue)
            }
            if MacAXAttributeRead.copyString(node, kAXRoleAttribute, context: context) == "AXWindow" { return nil }
            candidate = MacAXAttributeRead.copyElement(node, kAXParentAttribute, context: context)
        }
        return nil
    }

    func restore(context: MacOperationContext) -> Bool {
        guard let current = MacAXAttributeRead.copyElement(owner, barAttribute, context: context),
              CFEqual(current, scrollbar) else { return false }
        if isRestored(context: context) { return true }
        guard context.driver?.allowsAction(context: context) == true else { return false }
        guard (try? SystemMacAXElementSource.ensureRenderer(scrollbar, refresh: true, context: context)) != nil else { return false }
        guard context.driver?.allowsAction(context: context) == true else { return false }
        return AXUIElementSetAttributeValue(scrollbar, kAXValueAttribute as CFString, value) == .success
    }

    func isRestored(context: MacOperationContext) -> Bool {
        guard let current = MacAXAttributeRead.copyElement(owner, barAttribute, context: context),
              CFEqual(current, scrollbar),
              let observed = MacAXAttributeRead.copyRaw(scrollbar, kAXValueAttribute, context: context) as? NSNumber else { return false }
        return observed == value
    }

    func observedPosition(context: MacOperationContext) -> (value: Double, atEnd: Bool?)? {
        guard let current = MacAXAttributeRead.copyElement(owner, barAttribute, context: context),
              CFEqual(current, scrollbar),
              let observed = MacAXAttributeRead.copyRaw(scrollbar, kAXValueAttribute, context: context) as? NSNumber,
              observed.doubleValue.isFinite else { return nil }
        let position = observed.doubleValue
        guard let minimum = MacAXAttributeRead.copyRaw(scrollbar, kAXMinValueAttribute, context: context) as? NSNumber,
              let maximum = MacAXAttributeRead.copyRaw(scrollbar, kAXMaxValueAttribute, context: context) as? NSNumber,
              minimum.doubleValue.isFinite, maximum.doubleValue.isFinite,
              minimum.doubleValue < maximum.doubleValue,
              position >= minimum.doubleValue, position <= maximum.doubleValue else {
            return (position, nil)
        }
        return (position, position == maximum.doubleValue)
    }

    func wheelReadback(delta: Int32, context: MacOperationContext) -> String? {
        guard let after = observedPosition(context: context)?.value,
              delta > 0 ? after < value.doubleValue : after > value.doubleValue else { return nil }
        return "The target scrollbar moved from \(value.doubleValue) to \(after) in the requested direction."
    }
}
