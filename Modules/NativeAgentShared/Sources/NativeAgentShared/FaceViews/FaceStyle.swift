import SwiftUI
import Foundation
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif
// Blueprint: | `FaceStyle.swift` | Door-supplied card and group surfaces, the look of a quiet action button (`lever`; the face's own filled button when nil), the folded-run gap, the one gap between a face's sections the door may set (`gap`, the space seen between them at every boundary, folded runs included: the stack and its columns take off what each section's edges carry in the insets, a section that opens on its heading or closes on its words padding them by the same insets, and a heading sits a small step over its content; unset, the window's section spacing and the folded-run gap), how far a section's heading steps in to meet its content where the card draws no plate, row density, insets, type (a composition's leading figure and caption among it), the status inks, the glide a composition's value eases by, the well that keeps status words legible, the Reduce Motion animation gate, and the quiet ink a door may name for a drawing's secondary words (`faceSecondaryInk`, the HUD's glass ink there, so a chart's or canvas's captions never fall to a dimmer system level) |

public extension Animation {
    static func respecting(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

public struct FaceStyle: Sendable {
    public struct Inks: Sendable {
        public let calm: Color
        public let trouble: Color
        public let needsYou: Color

        public init(calm: Color, trouble: Color, needsYou: Color) {
            self.calm = calm; self.trouble = trouble; self.needsYou = needsYou
        }

        public static let system = Inks(calm: .green, trouble: .orange, needsYou: .teal)

        public func ink(_ status: PartFace.StatusTable.Status) -> Color {
            switch status {
            case .calm: calm
            case .trouble: trouble
            case .needsYou: needsYou
            }
        }
    }

    public var insets: EdgeInsets
    public let minimumHeight: CGFloat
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
    public let glide: Double
    public var lever: (@MainActor @Sendable (ButtonStyleConfiguration) -> AnyView)? = nil
    public var gap: CGFloat? = nil
    let card: @MainActor @Sendable (AnyView) -> AnyView
    let well: @MainActor @Sendable (AnyView) -> AnyView

    public init(insets: EdgeInsets, minimumHeight: CGFloat, title: Font, detail: Font, value: Font,
                elevation: Color, actionSurface: Color, answer: Color? = nil, groupSurface: Color? = nil, foldGap: CGFloat? = nil,
                headingInset: CGFloat = 0,
                figure: Font = .system(.title, design: .rounded, weight: .semibold), caption: Font = .caption, inks: Inks = .system,
                glide: Double = 0.35, well: @escaping @MainActor @Sendable (AnyView) -> AnyView = { $0 },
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
        self.figure = figure; self.caption = caption; self.inks = inks; self.glide = glide; self.well = well
        self.card = card
    }

    var stackGap: CGFloat { gap.map { max(0, $0 - insets.top - insets.bottom) } ?? NativeAgentSpacing.section }
    var columnGap: CGFloat { gap.map { max(0, $0 - insets.leading - insets.trailing) } ?? NativeAgentSpacing.section }
    var headingGap: CGFloat { gap == nil ? NativeAgentSpacing.eyebrowGap : max(0, NativeAgentSpacing.sm - insets.top) }

    public static let inherited = FaceStyle(
        insets: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16), minimumHeight: 30,
        title: .body.weight(.medium), detail: .callout, value: .callout.monospacedDigit(),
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
    @Entry var faceSecondaryInk: Color? = nil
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

    func body(content: Content) -> some View {
        content.confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { request in
            Button(request.label, role: request.role) { request.perform() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct FaceWidth: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content.environment(\.faceContainerWidth, width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

@MainActor @Observable final class FaceListWidth {
    var width: CGFloat = 0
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
    }
}

public extension View {
    @ViewBuilder func faceList(_ enabled: Bool = true) -> some View {
        if enabled { modifier(FaceListHost()) }
        else { environment(\.faceListWidth, nil) }
    }
}
