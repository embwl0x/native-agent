import AppKit
import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `SimpleThreadComposer.swift` | `SimpleComposer`: the shared field, Stop, Send and foot for a contact's or a helper's thread, one draft per recipient; a thread written to a contact takes no files, since its route carries words only |

struct SimpleComposer<Recipient: View>: View {
    @Environment(AppModel.self) private var appModel
    @FocusState private var focused: Bool
    let place: String
    var destination: String?
    let placeholder: String
    var stop: (() -> Void)?
    let send: (ComposerSnapshot) -> Void
    @ViewBuilder var recipient: Recipient

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: NativeAgentShellLayout.composerRadius, style: .continuous)
    }

    var body: some View {
        let draft = appModel.composerDraft(for: place)
        HouseGlassContainer {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
                    ComposerHand(session: destination ?? place, files: AppModel.takesFiles(destination ?? place) ? place : nil, focused: focused) {
                        ComposerField(draft: draft, placeholder: placeholder, lines: 1...8, focused: $focused, onSend: submit)
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: NativeAgentSpacing.xs) {
                        recipient
                        Spacer(minLength: 0)
                        ComposerSend(stop: stop, readiness: readiness, onSend: submit)
                    }
                }
                .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                .padding(.vertical, NativeAgentSpacing.md)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { focused = true }
                    HazeBottomGlow(cornerRadius: NativeAgentShellLayout.composerRadius)
                }
                .houseSurface(in: shape, opaqueFill: Color(nsColor: .controlBackgroundColor))
                .shellFocusRing(shape, focused: focused)
                ComposerFoot(draft: draft, readiness: readiness)
            }
        }
        .simpleRoomColumn(gutter: 0)
        .environment(\.layoutDirection, TranscriptDirection.layout)
    }

    private func readiness() -> ComposerReadiness { appModel.readiness(in: place, to: destination) }

    private func submit() {
        guard readiness() == .ready else { return }
        send(appModel.readFaceComposer(session: place))
    }
}

extension AppModel {
    func contactStop(_ thread: FaceSlot, in place: String) -> (() -> Void)? {
        let command = thread.select("flight.stop", as: ContactThreadFace.self) { face -> FaceContactThreadCommand? in
            guard let flight = face?.flight, flight.isRunning else { return nil }
            return face?.commands["flight:" + flight.record]
        }
        guard let command else { return nil }
        return { self.stopContact(command, in: place) }
    }
}
