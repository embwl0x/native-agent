import SwiftUI
import Foundation
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif
// Blueprint: | `FaceStyle.swift` | Door-supplied card and group surfaces, the look of a quiet action button (`lever`; the face's own filled button when nil), the folded-run gap, the one gap between a face's sections the door may set (`gap`, the space seen between them at every boundary, folded runs included: the stack and its columns take off what each section's edges carry in the insets, a section that opens on its heading or closes on its words padding them by the same insets, and a heading sits a small step over its content; unset, the window's section spacing and the folded-run gap), how far a section's heading steps in to meet its content where the card draws no plate, row density, insets, type (a composition's leading figure and caption among it, and the page title and the line under it a face draws itself, the system's large title and title 3 until the door names its own), the inks a drawing wears (`Inks`: calm, trouble and needsYou from the one table of materials unless the door names its own, a `bad` red at 4.5:1 or more on the light and dark card and the phone, the ink the house look says an act's outcome in (`outcome`: `bad` when its effects are known, else trouble), the track a switch shows when on (`on`, by default a green that keeps 3:1 or more against the system's white knob and against the light and dark row ground), `glass` the status inks pale enough to read 4.5:1 on clear glass's worst ground by `GlassLook`'s contrast model, its label plate the default glass look's shade (#121D22 at 94% in dark) unless the door builds it with its live look's own shade, the `lead` ink a lone series and a gauge's value draw in, the door's own `live` ink or none so live wears the foreground's full level, the near-opaque `plate` a label over marks sits on, and `series`, the public twelve-colour `palette` by default: blue, wheat, orchid, lilac, violet and rose, then each again at the other lightness, a dark and a light variant apiece, alternating light and deep so neighbours part in greyscale and for colour-blind readers, none on a status hue or the teal), the well that keeps status words legible, and the quiet ink a door may name for a drawing's secondary words (`faceSecondaryInk`, the HUD's glass ink there, so a chart's or canvas's captions never fall to a dimmer system level), and `facePageKit`, the house look, set by a page `FaceFence.keepsMain` does not keep and narrowed again by each section and row it keeps (those are drawn exactly as before, but that on a page, `facePage`, a row's detail stands beneath it and is read whole): on the Mac a row's name and status on one line with its detail full width beneath, a typed field on its own line, actions never over its words, switches, choices and fields in the house look, a status in one type with colour only for trouble, a glyph every row of a named group shares, carrying no state, left out, and the page's summary, headings and unplated rows on the heading inset; what may also be rearranged (the detail folded to two lines behind a chevron, actions in the status slot, one lead and the rest quiet, a destructive action or a flow's overflow in More) is only a row `FaceFence.staysPut` does not hold; `faceStaysPut`, set by such a row on its own controls, so a choice it sends at once keeps the system's segments; `facePageStage` and `chatStage`, the one `FaceStage` a kept page or a chat holds (`faceStage`, set once and never replaced, so showing or hiding it changes no environment value; elsewhere the standing one, always shown) saying whether the page or chat a view sits in is shown, or only folded out of sight with all it holds, or left, one inside another following it: self-running motion follows shown, while a reader, a presentation and what is typed end only when it is left, a face's confirmation out of sight with a fold and closed when the page is left, and a text input or shortcut under a left one disabled at the input (`faceInput`); `faceDrawing`, the stage for motion and measurement behind a covering layer or in a hidden pane; and `faceAsksMarkWaiting`, set by a page whose face marks what waits on the user with an ask, so only an ask wears the door's answer ink there, every other page keeping the answer ink on an attention row's lead |

public struct FaceStyle: Sendable {
    public struct Inks: Sendable, Equatable {
        public let calm: Color
        public let trouble: Color
        public let needsYou: Color
        public let bad: Color
        public let lead: Color
        public let live: Color?
        public let plate: Color
        public let series: [Color]
        public let on: Color

        public init(calm: Color, trouble: Color, needsYou: Color, bad: Color? = nil, lead: Color? = nil, live: Color? = nil,
                    plate: Color? = nil, series: [Color]? = nil, on: Color? = nil) {
            self.calm = calm; self.trouble = trouble; self.needsYou = needsYou
            self.on = on ?? Self.switchOn
            self.bad = bad ?? NativeAgentMaterial.failure
            self.lead = lead ?? .primary
            self.live = live
            self.plate = plate ?? Self.labelPlate
            self.series = series.flatMap { $0.isEmpty ? nil : $0 } ?? Self.palette
        }

        public static let system = Inks(calm: NativeAgentMaterial.calm, trouble: NativeAgentMaterial.trouble, needsYou: NativeAgentMaterial.needsYou)

        public static let glass = Inks(calm: .adaptive(dark: 0xCCFFCC, light: 0x136224), trouble: .adaptive(dark: 0xFFF0DF, light: 0x864800),
                                       needsYou: .adaptive(dark: 0xD6F9FF, light: 0x006B73), bad: .adaptive(dark: 0xFFEEED, light: 0xB32322),
                                       plate: Color.adaptive(dark: 0x121D22, light: 0xFFFFFF).opacity(0.94))

        public static let switchOn = Color.adaptive(dark: 0x248A3D, light: 0x136224)

        public static let labelPlate = Color.adaptive(dark: 0x1D1E21, light: 0xFFFFFF).opacity(0.94)

        public static let palette: [Color] = [
            .adaptive(dark: 0x73B1FF, light: 0x2460B7),
            .adaptive(dark: 0xEFDB8D, light: 0x8D792A),
            .adaptive(dark: 0xE66DB6, light: 0xA12D79),
            .adaptive(dark: 0xD3CEFA, light: 0x818AB1),
            .adaptive(dark: 0x9887E8, light: 0x553494),
            .adaptive(dark: 0xE0AEB8, light: 0x74424A),
            .adaptive(dark: 0xAFD5FE, light: 0x114081),
            .adaptive(dark: 0xBEAA5E, light: 0x605214),
            .adaptive(dark: 0xF6B3D8, light: 0xBF6D9D),
            .adaptive(dark: 0x9BABCB, light: 0x535B80),
            .adaptive(dark: 0xD2ACEE, light: 0x906EB5),
            .adaptive(dark: 0xBA8990, light: 0xAB7580)
        ]

        public func ink(_ status: PartFace.StatusTable.Status) -> Color {
            switch status {
            case .calm: calm
            case .trouble: trouble
            case .needsYou: needsYou
            }
        }

        func outcome(_ effects: FaceEffects) -> Color { effects == .known ? bad : trouble }
    }

    public var insets: EdgeInsets
    public var minimumHeight: CGFloat
    public let title: Font
    public let detail: Font
    public let value: Font
    public var elevation: Color
    public let actionSurface: Color
    public let answer: Color?
    public let groupSurface: Color
    public let foldGap: CGFloat?
    public var headingInset: CGFloat
    public let figure: Font
    public let caption: Font
    public let inks: Inks
    public var lever: (@MainActor @Sendable (ButtonStyleConfiguration) -> AnyView)? = nil
    public var gap: CGFloat? = nil
    public var pageTitle: Font = .largeTitle.weight(.semibold)
    public var pageLine: Font = .title3
    let card: @MainActor @Sendable (AnyView) -> AnyView
    let well: @MainActor @Sendable (AnyView) -> AnyView

    public init(insets: EdgeInsets, minimumHeight: CGFloat, title: Font, detail: Font, value: Font,
                elevation: Color, actionSurface: Color, answer: Color? = nil, groupSurface: Color? = nil, foldGap: CGFloat? = nil,
                headingInset: CGFloat = 0,
                figure: Font = .system(.title, design: .rounded, weight: .semibold), caption: Font = .caption, inks: Inks = .system,
                well: @escaping @MainActor @Sendable (AnyView) -> AnyView = { $0 },
                card: @escaping @MainActor @Sendable (AnyView) -> AnyView) {
        self.insets = insets
        self.minimumHeight = minimumHeight
        self.title = title
        self.detail = detail
        self.value = value
        self.elevation = elevation
        self.actionSurface = actionSurface
        self.answer = answer
        self.groupSurface = groupSurface ?? actionSurface
        self.foldGap = foldGap
        self.headingInset = headingInset
        self.figure = figure; self.caption = caption; self.inks = inks; self.well = well
        self.card = card
    }

    var stackGap: CGFloat { gap.map { max(0, $0 - insets.top - insets.bottom) } ?? NativeAgentSpacing.section }
    var columnGap: CGFloat { gap.map { max(0, $0 - insets.leading - insets.trailing) } ?? NativeAgentSpacing.section }
    var headingGap: CGFloat { gap == nil ? NativeAgentSpacing.eyebrowGap : max(0, NativeAgentSpacing.sm - insets.top) }

    public static let inherited = FaceStyle(
        insets: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16), minimumHeight: 30,
        title: NativeAgentMaterial.rowTitle, detail: NativeAgentMaterial.rowDetail, value: NativeAgentMaterial.rowValue,
        elevation: .primary.opacity(0.04), actionSurface: inheritedSurface, card: { $0 })

    #if os(iOS)
    private static let inheritedSurface = Color(uiColor: .systemBackground)
    #else
    private static let inheritedSurface = Color(nsColor: .windowBackgroundColor)
    #endif
}

public extension EnvironmentValues {
    @Entry var faceStyle: FaceStyle = .inherited
    @Entry var faceListColumnWidth: CGFloat? = nil
    @Entry var faceHoldsDocuments = true
    @Entry var faceDrawnOnce = false
    @Entry var faceSecondaryInk: Color? = nil
    @Entry var facePageKit = false
    @Entry var facePage = false
    @Entry var faceAsksMarkWaiting = false
    @Entry var faceDrawing: FaceStage = .standing
    @Entry var facePageStage: FaceStage = .standing
    @Entry var chatStage: FaceStage = .standing
    @Entry var faceStaysPut = false
}

@Observable public final class FaceStage: @unchecked Sendable {
    public var shown: Bool
    public var reached = false
    public var folded = false
    public var left: Bool { !shown && !folded }
    public init(shown: Bool = true) { self.shown = shown }
    public static let standing = FaceStage()

    func turn(shown now: Bool, folded put: Bool, inFolded around: Bool) {
        let stays = !now && (put || around && !left)
        if folded != stays { folded = stays }
        if shown != now { shown = now }
    }
}

public extension View {
    func faceStage(_ key: WritableKeyPath<EnvironmentValues, FaceStage>, shown: Bool, reached: Bool = false, folded: Bool = false) -> some View {
        modifier(FaceStageHolder(key: key, shown: shown, reached: reached, folded: folded))
    }

    func faceInput() -> some View {
        modifier(FaceInput())
    }
}

struct FaceStageHolder: ViewModifier {
    let key: WritableKeyPath<EnvironmentValues, FaceStage>
    let shown: Bool
    let reached: Bool
    let folded: Bool
    @State private var stage: FaceStage

    init(key: WritableKeyPath<EnvironmentValues, FaceStage>, shown: Bool, reached: Bool, folded: Bool) {
        self.key = key
        self.shown = shown
        self.reached = reached
        self.folded = folded
        let stage = FaceStage(shown: shown)
        stage.reached = reached
        stage.folded = !shown && folded
        _stage = State(initialValue: stage)
    }

    @Environment(\.facePageStage) private var pageStage
    @Environment(\.chatStage) private var chatStage

    func body(content: Content) -> some View {
        let outer = key == \.chatStage ? chatStage : pageStage
        content.environment(key, stage)
            .focusedValue(\.faceStages, [stage, pageStage, chatStage])
            .onChange(of: [shown && outer.shown, folded, pageStage.folded || chatStage.folded], initial: true) { _, now in
                stage.turn(shown: now[0], folded: now[1], inFolded: now[2])
            }
            .onChange(of: reached) { stage.reached = $1 }
    }
}

public struct FaceStagesInFocus: FocusedValueKey {
    public typealias Value = [FaceStage]
}

public extension FocusedValues {
    var faceStages: [FaceStage]? {
        get { self[FaceStagesInFocus.self] }
        set { self[FaceStagesInFocus.self] = newValue }
    }
}

struct FaceInput: ViewModifier {
    @Environment(\.facePageStage) private var pageStage
    @Environment(\.chatStage) private var chatStage

    func body(content: Content) -> some View {
        content.disabled(pageStage.left || chatStage.left)
    }
}

struct FaceCard: ViewModifier {
    @Environment(\.faceStyle) private var style
    @Environment(\.faceFillsRow) private var fills
    func body(content: Content) -> some View {
        style.card(fills ? AnyView(content.frame(maxHeight: .infinity)) : AnyView(content))
    }
}

extension EnvironmentValues {
    @Entry var faceContainerWidth: CGFloat = 0
    @Entry var faceFillsRow = false
    @Entry var faceListWidth: FaceListWidth? = nil
    @Entry var faceListCompact: FaceListCompact? = nil
}

struct FaceListCompact: Equatable {
    let insets: CGFloat
    let value: Bool
}

@MainActor @Observable final class FaceConfirmations {
    enum Source: Equatable { case row(UUID), control(UUID) }

    struct Request {
        let source: Source
        let title: String
        let label: String
        let role: ButtonRole?
        let perform: @MainActor () -> Void
    }

    var pending: Request?
}

struct FaceDialogs: ViewModifier {
    #if os(macOS)
    @State private var confirmations = FaceConfirmations()
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(macOS)
        content.environment(confirmations)
            .modifier(FaceConfirmationDialog(pending: Binding(
                get: { confirmations.pending }, set: { confirmations.pending = $0 })))
        #else
        content
        #endif
    }
}

struct FaceConfirmationDialog: ViewModifier {
    @Binding var pending: FaceConfirmations.Request?
    @Environment(\.facePageStage) private var pageStage

    func body(content: Content) -> some View {
        content.confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil && pageStage.shown }, set: { if !$0, !pageStage.folded { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { request in
            Button(request.label, role: request.role) { request.perform() }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: pageStage.left) { _, left in if left { pending = nil } }
    }
}

struct FaceWidth: ViewModifier {
    @State private var width: CGFloat
    private let held: FacePageSession?

    init(held: FacePageSession) {
        self.held = held
        _width = State(initialValue: held.width)
    }

    init(starting width: CGFloat) {
        held = nil
        _width = State(initialValue: width)
    }

    func body(content: Content) -> some View {
        content.environment(\.faceContainerWidth, width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; held?.width = $0 }
    }
}

@MainActor @Observable final class FaceListWidth {
    var width: CGFloat = 0
    @ObservationIgnored let press = FacePress()
    @ObservationIgnored private var mounted: [UUID: Binding<Bool>] = [:]
    @ObservationIgnored private var reader: UUID?

    func attach(_ id: UUID, measuring: Binding<Bool>) {
        mounted[id] = measuring
        if reader == nil { reader = id }
        measuring.wrappedValue = reader == id
    }

    func detach(_ id: UUID) {
        mounted.removeValue(forKey: id)
        if reader == id {
            reader = mounted.keys.first
            if let reader { mounted[reader]?.wrappedValue = true }
        }
    }

    func measured(_ width: CGFloat, by id: UUID) {
        if reader == id { self.width = width }
    }
}

struct FaceListWidthProbe: ViewModifier {
    let list: FaceListWidth
    @State private var id = UUID()
    @State private var measuring = false

    func body(content: Content) -> some View {
        content.background {
            if measuring {
                Color.clear.allowsHitTesting(false).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { list.measured($0, by: id) }
            }
        }
        .onAppear { list.attach(id, measuring: $measuring) }
        .onDisappear { list.detach(id) }
    }
}

private struct FaceListHost: ViewModifier {
    @State private var list = FaceListWidth()
    @Environment(\.faceStyle) private var style

    func body(content: Content) -> some View {
        let insets = style.insets.leading + style.insets.trailing
        let given = list.width + insets
        content.environment(\.faceListCompact, FaceListCompact(insets: insets, value: given > 0 && given < 420))
            .environment(\.faceListWidth, list)
            .modifier(FaceDialogs())
            #if os(iOS)
            .gesture(FaceTouch(press: list.press))
            #endif
    }
}

public extension View {
    @ViewBuilder func faceList(_ enabled: Bool = true) -> some View {
        if enabled { modifier(FaceListHost()) }
        else { environment(\.faceListWidth, nil) }
    }
}
