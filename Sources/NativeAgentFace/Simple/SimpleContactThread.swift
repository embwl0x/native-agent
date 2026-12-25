import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleContactThread.swift` | A contact's thread as one transcript, headed by its name in a window and by its one line in a HUD pane's bar (`SimpleContactLine`), its separate conversations in one menu so the words keep the room, pending rows and their commands |

struct SimpleContactThread: View {
    let contactID: String
    var headed = true
    let openChat: () -> Void
    @Environment(AppModel.self) private var appModel
    private var place: SimpleThreadPlace { appModel.threadPlace(contactID) }
    private var spot: String { AppModel.contactPlace(contactID) }
    private var slot: FaceSlot { appModel.face.slot(.contactThread(contactID)) }
    private var name: String {
        appModel.face.slot(.contacts).select("label." + contactID, as: ContactsFace.self) {
            $0?.contacts.first { $0.id == contactID }?.label
        } ?? contactID
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                if headed {
                    SimpleThreadHeader(title: name, subtitle: slot.select("subtitle", as: ContactThreadFace.self) { $0?.subtitle } ?? "Conversation") {
                        SimpleContactMark(contactID: contactID, size: NativeAgentShellLayout.avatarLargeSize)
                    }
                }
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                    FaceReadStatus(state: slot.select("state", as: ContactThreadFace.self) { $0?.state })
                    if headed { SimpleLinkedChats(contactID: contactID, openChat: openChat) }
                    if let empty = slot.select("empty", as: ContactThreadFace.self, { $0?.emptyText }) {
                        Text(empty).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                    }
                }.simpleRoomColumn()
            }.padding(.bottom, NativeAgentSpacing.md)
            TranscriptDocumentView(sessionID: spot, presentation: "contact", handle: place.transcript)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                    SimpleThreadPending(slot: slot)
                }.simpleRoomColumn()
                if let restriction = slot.select("restriction", as: ContactThreadFace.self, { $0?.sendRestriction }) {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        Text(restriction).foregroundStyle(ShellInk.quiet)
                        if let stop = appModel.contactStop(slot, in: spot) { Button("Stop", action: stop).buttonStyle(.shellPlain) }
                    }
                    .font(ShellType.label)
                    .simpleRoomColumn()
                    .padding(.vertical, NativeAgentSpacing.lg)
                } else {
                    SimpleComposer(place: spot, placeholder: "Message \(name)", stop: appModel.contactStop(slot, in: spot), send: { submitted in
                        appModel.sendComposer(submitted, holding: nil, route: .contact(contactID))
                        place.transcript.goToLatest()
                    }) { EmptyView() }
                }
            }
        }
        .faceObservation(.key(.contactThread(contactID)))
        .faceObservation(.key(.conversation(session: spot)))
        .environment(\.layoutDirection, TranscriptDirection.layout)
    }
}

struct SimpleContactLine: View {
    let contactID: String
    let openChat: () -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let subtitle = appModel.face.slot(.contactThread(contactID)).select("subtitle", as: ContactThreadFace.self) { $0?.subtitle }
        SimpleThreadLine(title: HUDController.shared.title(of: .page), subtitle: subtitle) {
            SimpleContactMark(contactID: contactID, size: NativeAgentShellLayout.controlHeight)
        } trailing: {
            SimpleLinkedChats(contactID: contactID, openChat: openChat)
        }
    }
}

private struct SimpleContactMark: View {
    let contactID: String
    let size: CGFloat
    @Environment(AppModel.self) private var appModel

    var body: some View {
        if let contact = appModel.face.slot(.contacts).select("contact." + contactID, as: ContactsFace.self, {
            $0?.contacts.first { $0.id == contactID }
        }) { SimpleAvatar(contact: contact, size: size) }
    }
}

private struct SimpleLinkedChats: View {
    let contactID: String
    let openChat: () -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let sessions = appModel.face.slot(.contactThread(contactID)).select("linkedSessions", as: ContactThreadFace.self) { $0?.linkedSessions ?? [] }
        if !sessions.isEmpty {
            Menu(sessions.count == 1 ? "1 conversation" : "\(sessions.count) conversations") {
                ForEach(sessions, id: \.self) { session in
                    Button {
                        appModel.openConversation(session)
                        openChat()
                    } label: { SessionTitleLabel(sessionID: session) }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(ShellType.label)
            .foregroundStyle(ShellInk.quiet)
        }
    }
}

struct StaticFaceRow: View {
    let row: PartFace.Row
    @State private var session = FacePageSession()

    var body: some View {
        FaceView(face: PartFace(sections: [.init(id: "reading", rows: [row])]), door: ReadOnlyFaceDoor(),
                 session: session, retaining: false)
    }
}

struct SimpleThreadPending: View {
    let slot: FaceSlot

    var body: some View {
        let waiting = slot.select("waiting.ids", as: ContactThreadFace.self) { $0?.waiting.map(\.id) ?? [] }
        ForEach(waiting, id: \.self) { id in
            SimpleThreadPendingRow(slot: slot, kind: "waiting", id: id)
        }
        let queued = slot.select("queued.ids", as: ContactThreadFace.self) { $0?.queued.map(\.id) ?? [] }
        ForEach(queued, id: \.self) { id in
            SimpleThreadPendingRow(slot: slot, kind: "queued", id: id)
        }
    }
}

private struct SimpleThreadPendingRow: View {
    let slot: FaceSlot
    let kind: String
    let id: String

    var body: some View {
        let row = slot.select(kind + "." + id, as: ContactThreadFace.self) { face in
            kind == "waiting" ? face?.waiting.first { $0.id == id } : face?.queued.first { $0.id == id }
        }
        if let row {
            StaticFaceRow(row: row)
            SimpleThreadActions(command: slot.select("resend." + id, as: ContactThreadFace.self) { face in
                if case .resend? = face?.commands[id] { face?.commands[id] } else { nil }
            })
        }
    }
}

private struct SimpleThreadActions: View {
    let command: FaceContactThreadCommand?
    @Environment(AppModel.self) private var appModel
    @State private var busy = false
    @State private var issue: String?
    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            if let command {
                Button(command.label) { perform(command) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .disabled(busy)
            }
            if let issue { Text(issue).font(ShellType.caption).foregroundStyle(ShellInk.trouble).textSelection(.enabled) }
        }
    }

    private func perform(_ command: FaceContactThreadCommand) {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let act: FaceAct
                switch command {
                case .stop(let contact, let record): act = .stopContactMessage(contact: contact, record: record)
                case .resend(let contact, let item, let session): act = .resendContactMessage(contact: contact, item: item, session: session)
                }
                _ = try await appModel.client.act(act).checkedCommit()
            } catch { issue = error.localizedDescription }
        }
    }
}

extension FaceActReply {
    func checkedContactAcceptance() throws {
        switch self {
        case .committed: return
        case .failed(let failure), .refused(let failure): throw failure
        default: throw FaceActionFeedback.unexpected("contact send acceptance")
        }
    }
}
