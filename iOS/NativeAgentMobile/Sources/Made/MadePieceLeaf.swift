import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `MadePieceLeaf.swift` | A piece from Make standing in a page at its small size: what it is in plain words, its picture once the file is on this phone, and the whole of it when touched |

struct MadePieceLeaf: View {
    let words: String
    let thing: MadeThing
    @State private var picture: UIImage?

    init?(_ block: PartFace.Block) {
        guard block.kind == "leaf", block.key.hasPrefix("piece:"), !block.isStandingTable, let ref = block.ref else { return nil }
        let said = block.alt.flatMap { $0.contains(" I made") ? $0 : nil } ?? "Something I made"
        words = said
        thing = MadeThing(subject: .piece(ref: ref, version: block.revision.flatMap(Int.init)), name: Self.title(said), type: "")
    }

    private static func title(_ words: String) -> String {
        guard let made = words.range(of: " I made") else { return words }
        let named = words[..<made.lowerBound]
        return named.range(of: ", ", options: .backwards).map { String(named[..<$0.lowerBound]) } ?? words
    }

    var body: some View {
        PhoneOpens(PhoneThing(.made(thing, nil, shown: nil))) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
                }
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text(words).font(.callout).foregroundStyle(AlivePalette.text).lineLimit(4)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote).foregroundStyle(AlivePalette.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(words)
        .accessibilityHint("Fills the screen with it")
        .task(id: thing.subject) {
            picture = nil
            let image = await MadeThumbnail.image(thing, preview: nil)
            if !Task.isCancelled { picture = image }
        }
    }
}
