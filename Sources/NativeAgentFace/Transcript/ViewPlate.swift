import NativeAgentShared
import SwiftUI
// Blueprint: | `ViewPlate.swift` | `ViewPlate`: the one surface a view wears in the conversation, on screen and drawn for the agent alone: its title with the words beside it, its line, its face at its natural height up to `ceiling` (less in a small chat) and scrolling inside past it, and to the row that holds the found place, and its foot; and `ViewLevers`, a pane's published levers told apart: Send, and the quiet words |

struct ViewPlate<Beside: View, Content: View, Foot: View>: View {
    let title: String
    let line: FaceLineView?
    var dragged: (@MainActor (CGPoint?) -> Void)?
    var scrolls = true
    @ViewBuilder let beside: Beside
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot
    @Environment(\.pageSheetRoom) private var room
    @Environment(\.findMarks) private var found
    @Environment(\.findLanded) private var landed
    @State private var viewport: CGRect?
    @State private var waits: (landing: FindMarks.Landing, frame: CGRect)?
    @State private var reached: FindMarks.Landing?
    @State private var natural: CGFloat = 0
    @State private var lifted = false

    private func land(_ landing: FindMarks.Landing, _ frame: CGRect, by reader: ScrollViewProxy) {
        guard let viewport else { return waits = (landing, frame) }
        if reached != landing, let item = landing.item, !(viewport.minY...max(viewport.minY, viewport.maxY)).contains(frame.midY) {
            reader.scrollTo(item, anchor: UnitPoint(x: 0, y: landing.depth))
        } else { landed?(landing, frame) }
        reached = landing
    }

    private var ceiling: CGFloat { min(ViewPlateRoom.ceiling, room?.size.map { max(ViewPlateRoom.least, $0.height * ViewPlateRoom.share) } ?? .infinity) }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                Text(title, found: found, .heading)
                    .landsFound(found, .heading)
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(found?.landing(at: .heading) == nil ? 1 : nil)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: HUDMotion.slop).onChanged { value in
                        guard !lifted, let dragged else { return }
                        lifted = true
                        dragged(value.startLocation)
                    }.onEnded { _ in
                        lifted = false
                        dragged?(nil)
                    }, isEnabled: dragged != nil)
                beside
            }
            if let line {
                line.font(ShellType.label).foregroundStyle(ShellInk.quiet).fixedSize(horizontal: false, vertical: true)
            }
            if scrolls {
                UpTo(height: ceiling) {
                    ScrollViewReader { reader in
                        ScrollView {
                            content
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                                .environment(\.findLanded, FindLanded { land($0, $1, by: reader) })
                        }
                        .scrollDisabled(natural <= ceiling)
                        .scrollBounceBehavior(.basedOnSize)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FindMarks.space)) } action: { frame in
                            viewport = frame
                            guard let waits else { return }
                            self.waits = nil
                            land(waits.landing, waits.frame, by: reader)
                        }
                    }
                }
            } else {
                content.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            foot
        }
        .padding(ViewPlateRoom.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.faceStyle, .hudPane)
        .shellPlate()
        .plateWords()
    }
}

enum ViewPlateRoom {
    static let ceiling: CGFloat = 480
    static let least: CGFloat = 200
    static let share: CGFloat = 0.55
    static let inset = NativeAgentSpacing.md

    static func body(_ face: PartFace) -> PartFace {
        face.bare(line: nil)
    }
}

struct UpTo: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let fit = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width ?? fit.width, height: min(fit.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct ViewLevers {
    let item: FaceItemID
    let title: String?
    let actions: [PartFace.Action]

    init(_ sections: [PartFace.Section]) {
        let held = sections.lazy.compactMap { section in
            section.allRows.first { $0.actions?.contains { $0.id == "pane.close" } == true }.map { (section.id, $0) }
        }.first
        item = FaceItemID(section: held?.0 ?? "", row: held?.1.id ?? "")
        title = held?.1.title
        actions = held?.1.actions ?? []
    }

    var send: PartFace.Action? { action("pane.send") }
    var out: PartFace.Action? { action("pane.out") }
    var close: PartFace.Action? { action("pane.close") }
    var quiet: [PartFace.Action] { actions.filter { $0.id != "pane.send" } }

    private func action(_ id: String) -> PartFace.Action? { actions.first { $0.id == id } }
}
