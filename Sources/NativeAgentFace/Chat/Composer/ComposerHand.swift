import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ComposerHand.swift` | `ComposerHand`: a composer's field with what the user holds in the conversation it sends to on one quiet line over it, inside the same box: words while the field is typed in, a thing taken by name or from another app at once, a picture as itself; pressing the line goes to its place, or opens the made piece it names, a thing from outside has no place to go to, × lets go, and it comes and goes with the box's own height. Over that line stand the files that go with the message (`files`, the place that holds them, nil where the recipient takes none), and what is dropped or pasted here (`composerTakes`) joins them |

extension EnvironmentValues {
    @Entry var composerTakes: FaceAction<[NSItemProvider]>? = nil
}

struct ComposerHand<Field: View>: View {
    let session: String
    let files: String?
    let focused: Bool
    var goTo: ((InHand) -> Void)?
    @ViewBuilder let field: Field
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hand = appModel.hand(in: session)
        let shown = hand?.thing.flatMap { focused || $0.byName ? $0 : nil }
        VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
            if let files { ChatComposerTray(session: files) }
            if let hand, let shown {
                HStack(spacing: NativeAgentSpacing.sm) {
                    if goTo != nil && !shown.outside || shown.madePiece != nil {
                        Button {
                            if shown.spot != nil { ThingOpening.returnTo(shown, session: session, appModel) }
                            else if let piece = shown.madePiece, shown.message.isEmpty { MadeHand.show(piece.reference, version: piece.version, appModel) }
                            else { goTo?(shown) }
                        } label: { words(shown) }
                            .buttonStyle(.plain)
                            .help("Go to it")
                    } else { words(shown) }
                    ShellCloseGlyph(label: "Let go of this") { hand.letGo() }
                }
                .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottomLeading))
            }
            field.faceAction(\.composerTakes, files.map { taking($0) })
        }
        .modifier(ChatAttachmentDropTarget(isEnabled: files != nil) { providers in
            guard let files else { return false }
            taking(files)(providers)
            return true
        })
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: shown == nil)
    }

    private func taking(_ place: String) -> @MainActor @Sendable ([NSItemProvider]) -> Void {
        { [appModel] in ChatAttachmentTypeResolver.attachProviders($0, appModel: appModel, sessionId: place) }
    }

    private func words(_ held: InHand) -> some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            if held.byName {
                if let picture = picture(held) {
                    Image(nsImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else { Image(systemName: held.kind.symbol) }
            }
            Text(held.shown).lineLimit(1).truncationMode(.tail)
        }
        .transcriptFont(ShellType.labelSize)
        .foregroundStyle(ShellInk.quiet)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((held.asked == nil ? "Asking about " : "Answering ") + held.shown)
    }

    private func picture(_ held: InHand) -> NSImage? {
        guard held.kind == .picture, let block = held.start?.block else { return nil }
        if let piece = held.madePiece { return MadePictures.of(piece.reference + "/" + piece.version).image() }
        return appModel.picture.conversation(session).thing(block)?.picture.flatMap { DecodedImages.held($0) }
    }
}
