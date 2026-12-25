import SwiftUI
// Blueprint: | `FaceDetailLines.swift` | A row's detail on its own full-width lines in the door's detail type and quiet ink: whole as written, never folded or cut, unless the row may be rearranged (`folds`); then to two lines (its lines joined into one run, or kept as they are when the row is whole) and truncated at the tail; only when words are hidden a quiet chevron beside the last line opens the whole detail as written and folds it again, held open by the page's session under the row's item so it stays open when the row is built again, measured at the width it is given; a detail that holds the words Find is looking for is open while it does, the user's own fold untouched, with them washed where they stand (`FaceFound`); the row's spoken label already carries every word, so the chevron is not spoken |

struct FaceDetailLines: View {
    let detail: String
    var named: [PartFace.Named]?
    let whole: Bool
    let folds: Bool
    let session: FacePageSession
    let item: FaceItemID
    @Environment(\.faceStyle) private var style
    @Environment(\.faceFinds) private var finds
    @Environment(\.findMarks) private var found
    @State private var shown: CGFloat = 0
    @State private var full: CGFloat = 0

    private var folded: (words: String, named: [PartFace.Named]?) {
        whole ? (words: detail, named: named) : PartFace.Named.lined(detail, named, "detail")
    }
    private var held: Bool { FaceFound.opens(detail, finds, found, .line) }
    private var open: Bool { held || session[open: .detail(item)] }

    var body: some View {
        if folds { folding(folded) } else {
            FaceWords(words: detail, named: named, field: "detail", finds: finds).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(style.detail).foregroundStyle(.secondary)
        }
    }

    private func folding(_ folded: (words: String, named: [PartFace.Named]?)) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: NativeAgentSpacing.xs) {
            FaceWords(words: open ? detail : folded.words, named: open ? named : folded.named, field: "detail", finds: finds)
                .lineLimit(open ? nil : 2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .topLeading) {
                    Text(folded.words).fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                }
            if !held, open || full > shown + FaceInk.rule {
                Button {
                    NativeAgentMotion.show(.moved) { session[open: .detail(item)].toggle() }
                } label: {
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Less" : "More")
                .accessibilityHidden(true)
            }
        }
        .font(style.detail)
        .foregroundStyle(.secondary)
    }
}
