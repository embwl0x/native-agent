import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView+Plan.swift` | `FaceRowPlan`: what a `FaceRowView` draws and where, as plain values its parts take (the row, its look, width and fit, which slot its actions take, whether an act waits, its measured control width), equal when nothing drawn changed so a part is skipped; and the leaf parts that take only the words they draw: the title (`FaceRowTitle`), the detail on the title's line (`FaceRowDetail`), the two beside one another when they fit (`FaceRowBeside`) and the marks before the title (`FaceRowMarks`: a timeline dot, the disclosure chevron, a wait, the glyph) |

struct FaceRowPlan: Equatable {
    #if os(iOS)
    static let chevron: CGFloat = 28
    static let spinner: CGFloat = 28
    #else
    static let chevron: CGFloat = 24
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
    let detailFitsBeside: Bool
    let trailingWidth: CGFloat
    let titleLeading: CGFloat
    let selectsInlineText: Bool
    let pending: Bool
    let cancelling: Bool
    let label: String
    let answers: [PartFace.Action]

    var showing: Bool { hovering || focused }
    var floats: Bool { row.group.isEmpty && !slotsActions && !(look && speaks) }
    var fieldApart: Bool { look && row.control?.text != nil }
}

struct FaceRowTitle: View {
    let title: String
    let whole: Bool
    let tone: PartFace.Tone?
    let quiet: Bool
    @Environment(\.faceStyle) private var style

    init(_ plan: FaceRowPlan) {
        title = plan.row.title
        whole = plan.whole
        tone = plan.row.tone
        quiet = plan.sectionStyle == .note
    }

    var body: some View {
        FaceWordTitle(title: title, whole: whole).font(style.title)
            .foregroundStyle(tone == .failed ? AnyShapeStyle(FaceTone.color(.failed, inks: style.inks))
                : tone == .quiet || quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    }
}

struct FaceRowDetail: View {
    let detail: String?
    let whole: Bool
    @Environment(\.faceStyle) private var style

    init(_ plan: FaceRowPlan) {
        detail = plan.row.detail
        whole = plan.whole
    }

    var body: some View {
        if let detail, !detail.isEmpty {
            if whole {
                Text(detail).font(style.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                let singleLine = detail.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !singleLine.isEmpty {
                    Text(singleLine).font(style.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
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
    let title: String
    let waiting: Bool
    let glyph: String?
    let item: FaceItemID
    let session: FacePageSession
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(plan: FaceRowPlan, act: FaceRowAct) {
        tone = plan.row.tone
        timeline = plan.sectionStyle == .timeline
        leading = plan.leading
        discloses = plan.discloses
        disclosed = plan.disclosed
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
                withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) {
                    session[open: .row(item)].toggle()
                }
            } label: {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(disclosed ? 90 : 0))
                    .frame(width: FaceRowPlan.chevron, height: FaceRowPlan.chevron)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text((disclosed ? "Collapse " : "Expand ") + title))
            .accessibilityValue(disclosed ? "Expanded" : "Collapsed")
        }
        if waiting { ProgressView().controlSize(.small) }
        if let glyph {
            Image(systemName: glyph).foregroundStyle(FaceTone.ink(tone, inks: style.inks)).frame(width: 18)
                .accessibilityHidden(true)
        }
    }
}
