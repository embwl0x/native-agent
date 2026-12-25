import CoreGraphics
import Foundation
import SwiftUI
// Blueprint: | `FindMarks.swift` | `FindMarks`: where the words being found stand in one hosted view and which of those places is the current one, looked up by the piece a view draws (a row's own through `on`) and handed down its environment so the view that draws the words grounds each match: soft, or firm for the current; the piece that holds the current one tells whoever holds the view where it stands (`landsFound`, `FindLanded`) |

public struct FindMarks: Equatable, Sendable {
    public typealias Kind = TranscriptFindText.Kind
    public typealias Source = TranscriptFindText.Source

    public struct Landing: Hashable, Sendable {
        public let place: Int
        public let item: FaceItemID?
        public let depth: CGFloat
    }

    private struct Held: Equatable, Sendable {
        let text: String
        let ranges: [NSRange]
        let first: Int
    }

    private struct Current: Equatable, Sendable {
        let place: Int
        let source: Source
        let index: Int
    }

    public static let space = "transcript.attachment"
    public static let softInk = 0.12
    public static let currentInk = 0.3
    public static let currentRim = 0.55

    private let words: FindWords
    private var held: [Source: Held]
    private var current: Current?
    private var item: FaceItemID?

    public init?(_ text: TranscriptFindText, words: FindWords) {
        var held: [Source: Held] = [:], first = 0
        for piece in text.pieces {
            let ranges = words.ranges(in: piece.text)
            guard !ranges.isEmpty else { continue }
            if held[piece.source] == nil { held[piece.source] = Held(text: piece.text, ranges: ranges, first: first) }
            first += ranges.count
        }
        guard !held.isEmpty else { return nil }
        (self.words, self.held) = (words, held)
    }

    public func standing(at place: Int?) -> Self {
        var marks = self
        marks.current = place.flatMap { place in
            held.first { $0.value.first <= place && place < $0.value.first + $0.value.ranges.count }
                .map { Current(place: place, source: $0.key, index: place - $0.value.first) }
        }
        return marks
    }

    public func drawn(as rows: [String: String]) -> Self {
        func moved(_ source: Source) -> Source {
            guard let item = source.item, let row = rows[item.row] else { return source }
            return Source(source.kind, of: FaceItemID(section: item.section, row: row))
        }
        var marks = self
        marks.held = Dictionary(held.map { (moved($0.key), $0.value) }) { first, _ in first }
        marks.current = current.map { Current(place: $0.place, source: moved($0.source), index: $0.index) }
        return marks
    }

    func on(_ item: FaceItemID) -> Self {
        var marks = self
        marks.item = item
        return marks
    }

    public var currentSource: Source? { current?.source }
    public var currentPlace: Int? { current?.place }

    public func landing(at kind: Kind = .words) -> Landing? {
        guard let current, current.source == Source(kind, of: item), let held = held[current.source] else { return nil }
        let depth = (CGFloat(held.ranges[current.index].location) + 0.5) / CGFloat(max(1, held.text.utf16.count))
        return Landing(place: current.place, item: item, depth: min(1, depth))
    }

    func grounded(_ drawn: AttributedString, _ kind: Kind) -> AttributedString {
        let source = Source(kind, of: item)
        guard let held = held[source] else { return drawn }
        let plain = String(drawn.characters)
        var out = drawn
        for (index, range) in (plain == held.text ? held.ranges : words.ranges(in: plain)).enumerated() {
            guard let ground = Range(range, in: out) else { continue }
            let firm = current?.source == source && current?.index == index
            out[ground].backgroundColor = Color.primary.opacity(firm ? Self.currentInk : Self.softInk)
        }
        return out
    }
}

public struct FindLanded: Equatable {
    private let at: @MainActor (FindMarks.Landing, CGRect) -> Void

    public init(_ at: @escaping @MainActor (FindMarks.Landing, CGRect) -> Void) { self.at = at }

    @MainActor public func callAsFunction(_ landing: FindMarks.Landing, _ frame: CGRect) { at(landing, frame) }

    public static func == (lhs: FindLanded, rhs: FindLanded) -> Bool { true }
}

extension EnvironmentValues {
    @Entry public var findMarks: FindMarks? = nil
    @Entry public var findLanded: FindLanded? = nil
}

private struct FindLandingReport: ViewModifier {
    let landing: FindMarks.Landing?
    @Environment(\.findLanded) private var landed

    func body(content: Content) -> some View {
        content.background {
            if let landing {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FindMarks.space)) } action: { frame in
                        landed?(landing, CGRect(x: frame.minX, y: frame.minY + frame.height * landing.depth, width: frame.width, height: 0))
                    }
                    .id(landing)
            }
        }
    }
}

extension View {
    public func landsFound(_ found: FindMarks?, _ kind: FindMarks.Kind = .words) -> some View {
        modifier(FindLandingReport(landing: found?.landing(at: kind)))
    }
}

extension Text {
    public init(_ words: String, found: FindMarks?, _ kind: FindMarks.Kind = .words) {
        if let found { self.init(found.grounded(AttributedString(words), kind)) } else { self.init(words) }
    }

    public init(_ words: AttributedString, found: FindMarks?, _ kind: FindMarks.Kind = .words) {
        self.init(found?.grounded(words, kind) ?? words)
    }
}
