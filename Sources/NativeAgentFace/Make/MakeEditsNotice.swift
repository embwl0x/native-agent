import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MakeEditsNotice.swift` | What a changed Make piece says above itself: its last save; words that no longer have a certain place, with what stood there when they were written, what stands nearest now and yours, to use, copy or let go; each change whose thing is gone from the newest version, one line each until it is let go; a save that was refused with Save again, and a newer version not read yet with Read again; `MakeNoticeLine`, the shape every such line has |

struct MakeEditsNotice<Piece: MakePiece>: View {
    let edits: MakeEdits<Piece>
    let shown: Piece
    let use: (MakeEdits<Piece>.Conflict, Piece.Spot) -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        if let said = MakePieceWords.shared.said[edits.reference] {
            Text(said).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
        }
        ForEach(edits.conflicts) { held in
            let now = shown.nearest(held.spot)
            MakeNoticeLine(words: [Piece.spotChanged, Piece.opened(held.spot),
                  now.map { ($0.name.map { $0 + " reads now" } ?? "Theirs") + ": \u{201C}" + $0.words + "\u{201D}" },
                  "Yours: \u{201C}" + held.words + "\u{201D}"]) {
                if let now {
                    Button(held.isBeingLaid ? "Saving yours\u{2026}" : "Use yours there") { use(held, now.spot) }.disabled(held.isBeingLaid)
                    Button("Keep theirs") { edits.letGo(held.id) }.disabled(held.isBeingLaid)
                } else {
                    Button("Copy yours") { MacClipboard.copyForUser(held.words) }
                    Button("Discard yours") { edits.letGo(held.id) }.disabled(held.isBeingLaid)
                }
            }
        }
        ForEach(edits.misses) { miss in
            MakeNoticeLine(words: [miss.words]) { Button("OK") { edits.letGo(miss: miss.id) } }
        }
        if let refusal = edits.refusal {
            MakeNoticeLine(words: [refusal, "What you changed is still here, over the saved \(Piece.noun)."]) {
                Button("Save again") { edits.saveAgain(appModel) }
                Button("Put the saved one back") { edits.putBack() }
            }
        } else if edits.isBehind {
            MakeNoticeLine(words: ["This \(Piece.noun) changed while you were changing it. Your change goes onto the newer version, which I haven't read yet."]) {
                Button(edits.isReading ? "Reading…" : "Read again") { edits.readAgain(appModel) }.disabled(edits.isReading)
                Button("Put the saved one back") { edits.putBack() }
            }
        }
    }
}

struct MakeNoticeLine<Buttons: View>: View {
    let words: [String?]
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            ForEach(words.compactMap { $0 }, id: \.self) { Text($0) }
            HStack(spacing: NativeAgentSpacing.sm) { buttons }.buttonStyle(.shellPlain)
        }
        .font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
    }
}

extension View {
    func makeHeld(_ held: Bool) -> some View {
        opacity(held ? 0 : 1).disabled(held).accessibilityHidden(held)
    }
}
