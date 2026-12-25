import SwiftUI
// Blueprint: | `FaceNamed.swift` | What a face draws of a thing with an `about` name outside a drawing: the quiet ground behind it while its name is pointed at (`FaceNamedGround`), the target over it that a pointer, a click, the keyboard and VoiceOver point and hold with, and that VoiceOver can ask about where the name is a thing to ask about (`FaceNamedTarget`), and the two over a block, or over the lines of a grid whose cells say which line they are, the names in its words over the lines' own |

struct FaceNamedPlace: Identifiable, Equatable {
    let id: Int
    let name: String
    let rect: CGRect
}

struct FaceNamedGround: View {
    let name: String?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = name != nil && attention?.name == name
        RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous)
            .fill(Color.primary.opacity(shown ? (contrast == .increased ? 0.2 : 0.1) : 0))
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: shown)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if os(iOS)
extension EnvironmentValues {
    @Entry public var askTableCell: (@MainActor @Sendable (InHand.Point) -> Void)? = nil
}
#endif

struct FaceNamedTarget: View {
    let name: String
    var link: String? = nil
    var x: PartFace.Chart.X? = nil
    var point: InHand.Point? = nil
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @FocusState private var focused: Bool
    @State private var id = UUID()
    #if os(iOS)
    @Environment(\.askTableCell) private var askTableCell
    #endif

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { attention?.hold(name, link: link, x: x, point: point) }
            .onHover { attention?.point($0 ? name : nil, link: link, x: $0 ? x : nil, point: $0 ? point : nil, by: id) }
            #if os(macOS)
            .pointerStyle(.link)
            .focusable().focusEffectDisabled().focused($focused)
            .onChange(of: focused) { _, now in attention?.point(now ? name : nil, link: link, x: now ? x : nil, point: now ? point : nil, by: id) }
            .onKeyPress(keys: [.return, .space]) { _ in
                attention?.hold(name, link: link, x: x, point: point)
                return .handled
            }
            #endif
            .onDisappear { attention?.point(nil, by: id) }
            .accessibilityElement()
            .accessibilityLabel(Text("Point at " + (point?.line ?? name)))
            .accessibilityAddTraits(attention?.holding == name && attention?.heldPoint == point ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { attention?.hold(name, link: link, x: x, point: point, byPerson: false) }
            .accessibilityActions {
                if let attention, attention.asks != nil { Button("Ask about this") { attention.ask(about: name, point: point) } }
            }
            #if os(iOS)
            .accessibilityActions {
                if let point, let askTableCell { Button("Ask about this") { askTableCell(point) } }
            }
            #endif
    }
}

struct FaceNamedPlaces: View {
    let places: [FaceNamedPlace]
    let grounds: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(places) { place in
                Group {
                    if grounds { FaceNamedGround(name: place.name) } else { FaceNamedTarget(name: place.name) }
                }
                .frame(width: max(0, place.rect.width), height: max(0, place.rect.height))
                .offset(x: place.rect.minX, y: place.rect.minY)
            }
        }
    }
}

struct FaceNamedBlock: ViewModifier {
    let name: String?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        if let name {
            content
                .contentShape(Rectangle())
                .onTapGesture { attention?.hold(name) }
                .onHover { attention?.point($0 ? name : nil, by: id) }
                .background {
                    FaceNamedGround(name: name)
                    FaceNamedTarget(name: name)
                }
        } else { content }
    }
}

struct FaceNamedLineBounds: PreferenceKey {
    static let defaultValue: [Int: [Anchor<CGRect>]] = [:]

    static func reduce(value: inout [Int: [Anchor<CGRect>]], nextValue: () -> [Int: [Anchor<CGRect>]]) {
        value.merge(nextValue()) { $0 + $1 }
    }
}

struct FaceNamedLines: ViewModifier {
    let names: [Int: String]
    let worded: Bool
    let reach: CGFloat

    func body(content: Content) -> some View {
        if names.isEmpty, !worded { content } else {
            content
                .backgroundPreferenceValue(Text.LayoutKey.self) { words($0, grounds: true) }
                .backgroundPreferenceValue(FaceNamedLineBounds.self) { layer($0, grounds: true) }
                .overlayPreferenceValue(FaceNamedLineBounds.self) { layer($0, grounds: false) }
                .overlayPreferenceValue(Text.LayoutKey.self) { words($0, grounds: false) }
        }
    }

    private func words(_ laid: Text.LayoutKey.Value, grounds: Bool) -> some View {
        GeometryReader { proxy in FaceNamedPlaces(places: worded ? FaceWords.places(laid, proxy) : [], grounds: grounds) }
    }

    private func layer(_ bounds: [Int: [Anchor<CGRect>]], grounds: Bool) -> some View {
        GeometryReader { proxy in
            FaceNamedPlaces(places: names.sorted { $0.key < $1.key }.compactMap { line, name in
                guard let cells = bounds[line], let first = cells.first else { return nil }
                let all = cells.dropFirst().reduce(proxy[first]) { $0.union(proxy[$1]) }
                return FaceNamedPlace(id: line, name: name, rect: CGRect(x: -reach, y: all.minY - reach, width: proxy.size.width + 2 * reach,
                                                                         height: all.height + 2 * reach))
            }, grounds: grounds)
        }
    }
}

extension View {
    func faceNamedCell(_ line: Int, _ name: String?) -> some View {
        anchorPreference(key: FaceNamedLineBounds.self, value: .bounds) { name == nil ? [:] : [line: [$0]] }
    }
}
