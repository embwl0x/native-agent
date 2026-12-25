import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView+Plan.swift` | `FaceRowPlan`: what a `FaceRowView` draws and where, as plain values its parts take (the row, its look, width and fit, which slot its actions take, whether an act waits, its measured control width), equal when nothing drawn changed so a part is skipped; and the leaf parts that take only the words they draw: the title (`FaceRowTitle`), the detail on the title's line (`FaceRowDetail`), the two beside one another when they fit (`FaceRowBeside`) and the marks before the title (`FaceRowMarks`: a timeline dot, the disclosure chevron, level with the title and taking no more height than it, or its room in a section where another row unfolds, so every title starts at one edge, a wait, the glyph) |

struct FaceRowPlan: Equatable {
    static let glyph: CGFloat = 26
    #if os(iOS)
    static let chevron: CGFloat = 28
    static let chevronOverhang: CGFloat = 3
    static let spinner: CGFloat = 28
    #else
    static let chevron: CGFloat = 24
    static let chevronOverhang: CGFloat = 4
    static let spinner: CGFloat = 24
    #endif

    let row: PartFace.Row
    let sectionStyle: PartFace.Style
    let columns: [PartFace.Row]
    let leading: CGFloat
    let leadsStrip: Bool?
    let waiting: Bool
    let connectsTimeline: Bool
    let inList: Bool
    let look: Bool
    let moves: Bool
    let glyph: String?
    let measuresControl: Bool
    let width: CGFloat
    let compact: Bool
    let hovering: Bool
    let focused: Bool
    let discloses: Bool
    let disclosed: Bool
    let leavesArrow: Bool
    let rowInsets: EdgeInsets
    let speaks: Bool
    let clampsValueLabel: Bool
    let keepsActions: Bool
    let pill: Bool
    let slotsActions: Bool
    let holdsActions: Bool
    let actionsBeside: Bool
    let actionsOnHover: Bool
    let stripBeneath: Bool
    let whole: Bool
    let stacksDetail: Bool
    let detailBeneath: Bool
    let detailFolds: Bool
    let detailFitsBeside: Bool
    let trailingWidth: CGFloat
    let titleLeading: CGFloat
    let selectsInlineText: Bool
    let pending: Bool
    let landed: Bool
    let cancelling: Bool
    let label: String
    let answers: [PartFace.Action]

    var showing: Bool { hovering || focused }
    var works: Bool { pending || landed }
    var floats: Bool { row.group.isEmpty && !slotsActions && !(look && speaks) }
    var fieldApart: Bool { look && row.control?.text != nil }
    var opensOnly: Bool {
        row.open != nil && row.at == nil && row.meter == nil && row.value == nil && row.control == nil && row.group.isEmpty && !slotsActions
    }
}

struct FaceRowTitle: View {
    let title: String
    let named: [PartFace.Named]?
    let whole: Bool
    let tone: PartFace.Tone?
    let quiet: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.faceFinds) private var finds

    init(_ plan: FaceRowPlan) {
        title = plan.row.title
        named = plan.row.named
        whole = plan.whole
        tone = plan.row.tone
        quiet = plan.sectionStyle == .note
    }

    var body: some View {
        FaceWordTitle(title: title, whole: whole, finds: finds, named: named).font(style.title)
            .foregroundStyle(tone == .failed ? AnyShapeStyle(FaceTone.color(.failed, inks: style.inks))
                : tone == .quiet || quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    }
}

struct FaceRowDetail: View {
    let detail: String?
    let named: [PartFace.Named]?
    let whole: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.findMarks) private var found
    @Environment(\.faceFinds) private var finds

    init(_ plan: FaceRowPlan) {
        detail = plan.row.detail
        named = plan.row.named
        whole = plan.whole
    }

    var body: some View {
        if let detail, !detail.isEmpty {
            if whole || FaceFound.opens(detail, finds, found, .line) {
                FaceWords(words: detail, named: named, field: "detail", finds: finds).font(style.detail).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let single = PartFace.Named.lined(detail, named, "detail")
                if !single.words.isEmpty {
                    FaceWords(words: single.words, named: single.named, field: "detail", finds: finds).font(style.detail)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }
}

struct FaceRowBeside: View {
    let title: FaceRowTitle
    let detail: FaceRowDetail
    let measuresControl: Bool
    let detailFits: Bool

    init(_ plan: FaceRowPlan) {
        title = FaceRowTitle(plan)
        detail = FaceRowDetail(plan)
        measuresControl = plan.measuresControl
        detailFits = plan.detailFitsBeside
    }

    var body: some View {
        if measuresControl {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title.layoutPriority(1)
                if detailFits { detail }
            }
        } else if detail.detail?.isEmpty == false {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title.layoutPriority(1)
                    detail
                }
                .frame(idealWidth: CGFloat(title.title.count) * 7.5 + 132)
                title
            }
        } else { title }
    }
}

struct FaceRowMarks: View {
    let tone: PartFace.Tone?
    let timeline: Bool
    let leading: CGFloat
    let discloses: Bool
    let disclosed: Bool
    let leavesArrow: Bool
    let title: String
    let waiting: Bool
    let glyph: String?
    let item: FaceItemID
    let session: FacePageSession
    @Environment(\.faceStyle) private var style

    init(plan: FaceRowPlan, act: FaceRowAct) {
        tone = plan.row.tone
        timeline = plan.sectionStyle == .timeline
        leading = plan.leading
        discloses = plan.discloses
        disclosed = plan.disclosed
        leavesArrow = plan.leavesArrow
        title = plan.row.title
        waiting = plan.waiting
        glyph = plan.glyph
        item = act.item
        session = act.session
    }

    var body: some View {
        if timeline {
            Circle().fill(FaceTone.ink(tone, inks: style.inks)).frame(width: 7, height: 7).padding(.top, 6).offset(x: -leading)
                .accessibilityHidden(true)
        }
        if discloses {
            Button {
                NativeAgentMotion.show(.moved) {
                    session[open: .row(item)].toggle()
                }
            } label: {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(disclosed ? 90 : 0))
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: FaceRowPlan.chevron, height: FaceRowPlan.chevron)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -FaceRowPlan.chevronOverhang)
            .accessibilityLabel(Text((disclosed ? "Collapse " : "Expand ") + title))
            .accessibilityValue(disclosed ? "Expanded" : "Collapsed")
        }
        if leavesArrow { Color.clear.frame(width: FaceRowPlan.chevron, height: 1).accessibilityHidden(true) }
        if waiting { ProgressView().controlSize(.small) }
        if let glyph {
            Image(systemName: glyph).foregroundStyle(FaceTone.ink(tone, inks: style.inks)).frame(width: 18)
                .accessibilityHidden(true)
        }
    }
}
