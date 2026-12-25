import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDOrb.swift` | A folded pane in one circle of glass: the living mark for the card, a composer with a stroke for an unsent draft for chat, a still white dot on both for an unread answer, a pane's own line under its own demand or its title, the rim teal only while something waits on the user, moved by the same grip and unfolded by one click |

struct HUDOrb: View {
    let pane: HUDPane
    @State private var issue: String?

    var body: some View {
        if let appModel = HUDController.shared.appModel {
            let page = HUDController.shared.ownPage(pane)
            orb(line: issue != nil ? nil : page.flatMap { page in
                appModel.face.slot(.page(page)).select("hud.orbLine", as: PartFaceSnapshot.self) { $0?.line }
            })
            .modifier(FaceObservation(demand: page.map(FaceDemand.line), reported: $issue))
            .environment(appModel)
        }
    }

    @ViewBuilder private func mark(unsent: Bool) -> some View {
        if pane == .presence {
            AgentMarkAlive()
        } else {
            Capsule().strokeBorder(lineWidth: 1.5)
                .frame(height: 17)
                .overlay(alignment: .trailing) {
                    Image(systemName: "arrow.forward").resizable().scaledToFit()
                        .frame(width: 11, height: 11).padding(.trailing, 4)
                }
                .overlay(alignment: .leading) {
                    if unsent { Capsule().frame(width: 8, height: 2).padding(.leading, 5) }
                }
                .accessibilityHidden(true)
        }
    }

    private func orb(line: ViewLine?) -> some View {
        let hud = HUDController.shared
        let title = hud.title(of: pane), waits = hud.waits(pane)
        let unread = (pane == .chat || pane == .presence) && hud.replyWaiting != nil
        let unsent = pane == .chat && hud.hasDraft(includingListening: false)
        let value = "Folded" + (waits ? ". Waiting on you" : "") + (unread ? ". A new answer" : "") + (unsent ? ". Unsent draft" : "")
        let words = line.flatMap { $0.words.isEmpty ? nil : $0.words }
        let whole = [title, words].compactMap { $0 }.joined(separator: ": ")
        return Button { hud.unfold(pane) } label: {
            Group {
                if pane == .chat || pane == .presence {
                    mark(unsent: unsent)
                        .frame(width: NativeAgentShellLayout.avatarSize, height: NativeAgentShellLayout.avatarSize)
                        .overlay(alignment: .topTrailing) {
                            if unread { Circle().fill(.white).frame(width: 6, height: 6).accessibilityHidden(true) }
                        }
                } else {
                    Text(words ?? title)
                        .font(line?.tone.turns == true ? ShellType.captionSemibold : ShellType.caption)
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(NativeAgentSpacing.sm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .hudGlass(in: Circle())
        .overlay { if waits { Circle().strokeBorder(NativeAgentShell.needsYou, lineWidth: 2).allowsHitTesting(false) } }
        .hudGrip()
        .help(whole)
        .accessibilityLabel(whole)
        .accessibilityValue(value)
        .accessibilityHint("Unfolds it where it stands")
        .modifier(HUDPaneActs(pane: pane, away: true))
    }
}
