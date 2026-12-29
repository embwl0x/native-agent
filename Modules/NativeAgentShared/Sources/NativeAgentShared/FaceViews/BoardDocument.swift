import Foundation
import CoreFoundation
import CoreGraphics
import CoreText
#if os(macOS)
import AppKit
#endif
import SwiftUI
// Blueprint: | `BoardDocument.swift` | A board kept as a `.board` Make piece: one JSON document of elements, read, changed and written whole |

extension PartFace.Value {
    public var members: [String: PartFace.Value]? { if case .object(let fields) = self { fields } else { nil } }
    public var items: [PartFace.Value]? { if case .array(let values) = self { values } else { nil } }
}

public struct BoardDocument: Sendable, Equatable {
    public static let tableRef = "table"
    public static let type = "board"
    public static let viewType = "view"
    public static let reelType = "reel"
    public static func isBoard(type: String) -> Bool { type.lowercased() == Self.type }
    public static func holdsElements(type: String) -> Bool { [Self.type, viewType, reelType].contains(type.lowercased()) }

    public enum PaintColor: String, CaseIterable, Sendable {
        case white, yellow, green, blue, purple, peach, ink

        private static let terracotta = "terracotta"
        public static let acceptedNames = allCases.map(\.rawValue) + [terracotta]

        public init?(name: String?) {
            guard let name else { return nil }
            self.init(rawValue: name == Self.terracotta ? Self.peach.rawValue : name)
        }
    }

    public struct Element: Sendable, Equatable {
        public var fields: [String: PartFace.Value]
        public init(_ fields: [String: PartFace.Value]) { self.fields = fields }

        public var id: String { fields["id"]?.stringValue ?? "" }
        public var type: String { fields["type"]?.stringValue ?? "" }
        public func string(_ key: String) -> String? { fields[key]?.stringValue }
        public func number(_ key: String) -> Double? { fields[key]?.doubleValue }
        public var peerSigners: [String] {
            Set(["by", "changedBy", "crossedBy"].compactMap(string).filter { $0.hasPrefix("peer:") }).sorted()
        }
        public var numbers: [Double] {
            guard case .array(let values)? = fields["points"] else { return [] }
            return values.compactMap(\.doubleValue)
        }
        public mutating func set(_ key: String, _ value: Double) { fields[key] = .int(Int64(value.rounded())) }
    }

    public var fields: [String: PartFace.Value]
    public var elements: [Element]

    public struct Unreadable: LocalizedError, Sendable {
        public let message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public init(elements: [Element] = []) {
        fields = ["board": .int(1)]
        self.elements = elements
    }

    public init(_ text: String) throws {
        let value: PartFace.Value
        do { value = try JSONDecoder().decode(PartFace.Value.self, from: Data(text.utf8)) }
        catch { throw Unreadable(message: "It is not JSON.") }
        guard case .object(var top) = value, top["board"] == .int(1) else {
            throw Unreadable(message: "A board is a JSON object whose \"board\" is 1.")
        }
        guard case .array(let listed)? = top.removeValue(forKey: "elements") else {
            throw Unreadable(message: "A board holds its elements as an \"elements\" array.")
        }
        var seen = Set<String>()
        elements = try listed.enumerated().map { index, value in
            guard case .object(let fields) = value, case .string(let id)? = fields["id"], !id.isEmpty, case .string(_)? = fields["type"] else {
                throw Unreadable(message: "Element \(index + 1) is not an object with a string id and type.")
            }
            guard seen.insert(id).inserted else { throw Unreadable(message: "Two elements share the id \(id).") }
            return Element(fields)
        }
        fields = top
    }

    public var text: String {
        var top = fields
        top["elements"] = .array(elements.map { .object($0.fields) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(PartFace.Value.object(top)), let text = String(data: data, encoding: .utf8) else { return "" }
        return text + "\n"
    }

    public func element(_ id: String) -> Element? { elements.first { $0.id == id } }

    func positions(for count: Int) -> (String) -> Int? {
        guard count > 1 else { return { id in elements.firstIndex { $0.id == id } } }
        let positions = Dictionary(elements.enumerated().lazy.map { ($0.element.id, $0.offset) }) { first, _ in first }
        return { positions[$0] }
    }

    public static let flowTypes = ["row", "paragraph", "setting", "mark", "picture"]

    public var view: [String: PartFace.Value]? { fields["view"]?.members }

    public var viewFault: String? {
        guard let view else { return "a view needs its \"view\" object, {title, face} or {title, code}." }
        guard view["face"] == nil || view["code"] == nil else { return "a view has a face or code, not both." }
        if let face = view["face"], face.members == nil { return "its face is an object with sections." }
        if let code = view["code"], code.stringValue?.isEmpty != false { return "its code is JavaScript defining face(input)." }
        return nil
    }

    public func setting(_ id: String) -> PartFace.Value? {
        element(id).flatMap { $0.type == "setting" ? $0.fields["value"] : nil }
    }

    @discardableResult public mutating func move(_ ids: [String], dx: Double, dy: Double) -> Bool {
        guard let first = ids.first, dx.rounded() != 0 || dy.rounded() != 0 else { return false }
        var moved = false
        let group = ids.count > 1 ? Set(ids) : nil
        for index in elements.indices {
            let id = elements[index].id
            guard group?.contains(id) ?? (id == first) else { continue }
            guard let x = elements[index].number("x"), let y = elements[index].number("y") else { continue }
            elements[index].set("x", x + dx)
            elements[index].set("y", y + dy)
            moved = true
        }
        return moved
    }

    @discardableResult public mutating func resize(_ id: String, w: Double, h: Double) -> Bool {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return false }
        let before = (elements[index].number("w"), elements[index].number("h"))
        elements[index].set("w", w)
        elements[index].set("h", h)
        return before != (elements[index].number("w"), elements[index].number("h"))
    }

    @discardableResult public mutating func setText(_ id: String, _ text: String) -> Bool {
        guard let index = elements.firstIndex(where: { $0.id == id }), elements[index].string("text") != text else { return false }
        elements[index].fields["text"] = .string(text)
        return true
    }

    public static func mintID() -> String { "p" + UUID().uuidString.lowercased() }

    public var nextID: String {
        while true {
            let id = "e" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
            if element(id) == nil { return id }
        }
    }

    @discardableResult public mutating func add(_ fields: [String: PartFace.Value]) -> String {
        var fields = fields
        let asked = fields["id"]?.stringValue ?? ""
        let id = asked.isEmpty || element(asked) != nil ? nextID : asked
        fields["id"] = .string(id)
        elements.append(Element(fields))
        return id
    }

    @discardableResult public mutating func remove(_ id: String) -> Bool {
        let before = elements.count
        elements.removeAll { $0.id == id || ($0.type == "arrow" && ($0.string("from") == id || $0.string("to") == id)) }
        return elements.count != before
    }
}

#if os(macOS)
extension BoardGeometry {
    public static var macTextScale: CGFloat {
        min(max(NSFont.preferredFont(forTextStyle: .body, options: [:]).pointSize / 13, 0.85), 2)
    }
}
#endif

extension BoardDocument.Element {
    var boardStrokeWidth: CGFloat { CGFloat(number("width") ?? 3) }

    func boardFrame(table: Bool, title: String?, textScale: CGFloat) -> CGRect? {
        guard let x = number("x"), let y = number("y"), x.isFinite, y.isFinite else { return nil }
        switch type {
        case "shape", "container":
            let width = CGFloat(number("w") ?? 160)
            var height = CGFloat(number("h") ?? 80)
            guard width.isFinite, height.isFinite else { return nil }
            if table, type == "shape" {
                if let title {
                    let measured = Self.measured(AttributedString(title), width: max(1, width - 24),
                        font: boardFont(table: true, heading: true, textScale: textScale))
                    height = max(height, ceil(measured.height) + Self.boardCardTitlePadding(textScale: textScale))
                } else { height = boardNoteHeight(words: string("text") ?? "", textScale: textScale) }
            }
            return CGRect(x: x, y: y, width: width, height: height)
        case "text":
            let width = CGFloat(number("w") ?? 640)
            guard width.isFinite else { return nil }
            let words = Self.boardWords(string("text") ?? "")
            let measured = Self.measured(words.characters.isEmpty ? AttributedString(" ") : words,
                width: max(1, width), font: boardFont(textScale: textScale))
            return CGRect(x: x, y: y, width: max(ceil(measured.width), 24), height: ceil(measured.height))
        default: return nil
        }
    }

    func boardPoints(table: Bool, textScale: CGFloat) -> CGFloat {
        let size: CGFloat = switch string("size") ?? "" {
        case "title": 28
        case "large": 20
        case "small": 12
        default: type == "container" ? 15 : 14
        }
        return (table ? max(22, size) : size) * textScale
    }

    private func boardWeight() -> Font.Weight {
        switch string("size") ?? "" {
        case "title": .semibold
        case "large": .medium
        default: type == "container" ? .semibold : .regular
        }
    }

    nonisolated(unsafe) private static let measuredHeights = NSCache<NSString, NSNumber>()

    private func boardNoteHeight(words: String, textScale: CGFloat) -> CGFloat {
        let font = boardFont(table: true, textScale: textScale), width = max(1, CGFloat(number("w") ?? 160) - 24)
        let key = "\(width)|\(CTFontGetSize(font))|\(boardWeightValue)|\(words)" as NSString
        let needed: CGFloat
        if let known = unsafe Self.measuredHeights.object(forKey: key) { needed = CGFloat(known.doubleValue) } else {
            needed = Self.measured(Self.boardWords(words), width: width, font: font).height
            unsafe Self.measuredHeights.setObject(NSNumber(value: Double(needed)), forKey: key)
        }
        return ceil(max(CGFloat(number("h") ?? 80), needed + 16))
    }

    private var boardWeightValue: Double {
        switch boardWeight() {
        case .semibold: 0.3
        case .medium: 0.23
        default: 0
        }
    }

    static func boardCardTitlePadding(textScale: CGFloat) -> CGFloat { 22 * textScale + 22 }

    func boardFont(table: Bool = false, heading: Bool = false, textScale: CGFloat) -> CTFont {
        let font = CTFont(.system, size: boardPoints(table: table, textScale: textScale))
        return Self.styledFont(font, weight: heading ? 0.23 : boardWeightValue)
    }

    public func boardEditorFont(table: Bool, textScale: CGFloat, zoom: CGFloat) -> Font {
        let font = boardFont(table: table, textScale: textScale)
        return Font(CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * zoom, nil, nil))
    }

    private static func styledFont(_ font: CTFont, weight: Double, italic: Bool = false) -> CTFont {
        guard weight != 0 || italic else { return font }
        var traits = [kCTFontWeightTrait as String: weight]
        if italic { traits[kCTFontSlantTrait as String] = 0.2 }
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font),
            [kCTFontTraitsAttribute as String: traits] as CFDictionary)
        return CTFontCreateCopyWithAttributes(font, 0, nil, descriptor)
    }

    private static func inlineFont(_ font: CTFont, _ intent: InlinePresentationIntent) -> CTFont {
        let base = intent.contains(.code) ? CTFont(.userFixedPitch, size: CTFontGetSize(font)) : font
        if intent.contains(.emphasized) || intent.contains(.stronglyEmphasized) {
            let weight = intent.contains(.stronglyEmphasized) ? 0.4 :
                ((CTFontCopyTraits(base) as NSDictionary)[kCTFontWeightTrait as String] as? NSNumber)?.doubleValue ?? 0
            return styledFont(base, weight: weight, italic: intent.contains(.emphasized))
        }
        return base
    }

    private static func measured(_ words: AttributedString, width: CGFloat, font: CTFont) -> CGSize {
        let attributed = NSMutableAttributedString(string: "")
        for run in words.runs {
            let face = inlineFont(font, run.inlinePresentationIntent ?? [])
            attributed.append(NSAttributedString(string: String(words[run.range].characters),
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): face]))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        return CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: width, height: .greatestFiniteMagnitude), nil)
    }

    static func boardWords(_ text: String, font: CTFont? = nil) -> AttributedString {
        var words = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? .init(text)
        if let font { for run in words.runs {
            words[run.range].swiftUI.font = Font(inlineFont(font, run.inlinePresentationIntent ?? []))
        } }
        return words
    }
}
