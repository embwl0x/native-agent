import SwiftUI
// Blueprint: | `FaceWords.swift` | A face's words (its title, line, footers and its rows' title, detail and value) drawn whole as text: what Find holds in them washed where it stands (a row's by the page's Find, the chat's by `findMarks`, the found place telling where it landed), and a run named by a link of the face's own (`[the spike](about:spike)`) under a quiet dotted line with a ground and a target of its own wherever its line breaks put it, both at once; never a web link; and `FaceLineView`, a face's line where a host draws it itself |

public struct FaceLineView: View {
    private let line: String
    private let named: [PartFace.Named]?
    private let session: FacePageSession

    public init?(_ face: PartFace, session: FacePageSession) {
        guard let line = face.line, !line.isEmpty else { return nil }
        self.line = line
        named = face.named
        self.session = session
    }

    public var body: some View { FaceWords(words: line, named: named, field: "line").environment(session.attention) }
}

struct FaceWords: View {
    let words: String
    var named: [PartFace.Named]?
    var field = ""
    var finds = ""
    @Environment(\.findMarks) private var found

    private var kind: FindMarks.Kind? {
        switch field {
        case "title": .title
        case "detail": .line
        case "value": .value
        case "line": .caption
        default: nil
        }
    }

    var body: some View {
        let names = PartFace.Named.runs(named, field, in: words), kind = self.kind
        let landed = kind.flatMap { found?.landing(at: $0) } == nil ? nil : found
        if names.isEmpty, finds.isEmpty, found == nil { Text(words) } else {
            let washed = FaceFound.washed(words, finds, found, kind)
            if names.isEmpty { Text(washed).landsFound(landed, kind ?? .words) } else {
                Self.text(washed, names)
                    .backgroundPreferenceValue(Text.LayoutKey.self) { layer($0, grounds: true) }
                    .overlayPreferenceValue(Text.LayoutKey.self) { layer($0, grounds: false) }
                    .landsFound(landed, kind ?? .words)
            }
        }
    }

    private struct Name: TextAttribute { let name: String }

    static func text(_ words: String, _ named: [PartFace.Named]?, _ field: String) -> Text {
        let names = PartFace.Named.runs(named, field, in: words)
        return names.isEmpty ? Text(words) : text(AttributedString(words), names)
    }

    private static func text(_ words: AttributedString, _ names: [PartFace.Named]) -> Text {
        var text = Text(verbatim: "")
        var from = words.startIndex
        for entry in names {
            guard let range = Range(entry.range, in: words), range.lowerBound >= from else { continue }
            let named = Text(AttributedString(words[range])).underline(true, pattern: .dot, color: .secondary).customAttribute(Name(name: entry.about))
            text = Text("\(text)\(Text(AttributedString(words[from..<range.lowerBound])))\(named)")
            from = range.upperBound
        }
        return Text("\(text)\(Text(AttributedString(words[from...])))")
    }

    private func layer(_ laid: Text.LayoutKey.Value, grounds: Bool) -> some View {
        GeometryReader { proxy in FaceNamedPlaces(places: Self.places(laid, proxy), grounds: grounds) }
    }

    static func places(_ laid: Text.LayoutKey.Value, _ proxy: GeometryProxy) -> [FaceNamedPlace] {
        var places: [(name: String, rect: CGRect)] = []
        for anchored in laid {
            let origin = proxy[anchored.origin]
            for line in anchored.layout {
                var last: String?
                for run in line {
                    let name = run[Name.self]?.name
                    defer { last = name }
                    guard let name else { continue }
                    let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: -1)
                    if last == name, let held = places.last { places[places.count - 1].rect = held.rect.union(rect) } else { places.append((name, rect)) }
                }
            }
        }
        return places.enumerated().map { FaceNamedPlace(id: $0.offset, name: $0.element.name, rect: $0.element.rect) }
    }
}
