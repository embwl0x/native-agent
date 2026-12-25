import CoreGraphics
import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptThingRow.swift` | Pictures in a message open among their neighbors. The smaller pictures and files of a step stay in a single scrolling strip |

struct TranscriptThingRow: View {
    nonisolated static let tileHeight: CGFloat = 64
    let things: [FaceResolvedAttachment]
    let tiles: Bool

    var body: some View {
        Group {
            if tiles {
                ScrollView(.horizontal) {
                    HStack(spacing: NativeAgentSpacing.xs) { items }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(height: Self.tileHeight)
            } else {
                TranscriptPictureGrid { items }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tiles ? "What this step made" : things.count == 1 ? "Picture" : "\(things.count) pictures")
    }

    private var items: some View {
        let pictures = things.filter { $0.kind == "image" && $0.failure == nil }
        return ForEach(things, id: \.id) { thing in
            if thing.kind == "image" {
                MessageLocalImageAttachmentView(attachment: thing, among: pictures, grouped: !tiles, fills: tiles)
                    .frame(width: tiles ? Self.tileHeight * Self.shape(thing.pixels) : nil, height: tiles ? Self.tileHeight : nil)
            } else {
                MessageAttachmentChipView(attachment: thing, place: .thing(thing.id)).frame(maxWidth: 220)
            }
        }
    }

    private static func shape(_ pixels: CGSize?) -> CGFloat {
        guard let pixels, pixels.height > 0 else { return 4 / 3 }
        return min(2.2, max(0.5, pixels.width / pixels.height))
    }
}
