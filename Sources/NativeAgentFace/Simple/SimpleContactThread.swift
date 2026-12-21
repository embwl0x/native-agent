import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleContactThread.swift` | Finished contact-thread lines, links, pending rows and body-owned action receipts |

struct SimpleContactThread: View {
    let contactID: String
    let openChat: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var note: String?
    @State private var sending = false
    @State private var transcriptHandle = TranscriptDocumentHandle()
    private var slot: FaceSlot { appModel.face.slot(.contactThread(contactID)) }
    private var name: String {
        appModel.face.slot(.contacts).select("label." + contactID, as: ContactsFace.self) {
            $0?.contacts.first { $0.id == contactID }?.label
        } ?? contactID
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                SimpleThreadHeader(title: name, subtitle: slot.select("subtitle", as: ContactThreadFace.self) { $0?.subtitle } ?? "Conversation") {
                    if let contact = appModel.face.slot(.contacts).select("contact." + contactID, as: ContactsFace.self, {
                        $0?.contacts.first { $0.id == contactID }
                    }) { SimpleAvatar(contact: contact, size: NativeAgentShellLayout.avatarLargeSize) }
                }
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                    FaceReadStatus(state: slot.select("state", as: ContactThreadFace.self) { $0?.state })
                    linkedChats
                    if let empty = slot.select("empty", as: ContactThreadFace.self, { $0?.emptyText }) {
                        Text(empty).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                    }
                }.simpleRoomColumn()
            }.padding(.bottom, NativeAgentSpacing.md)
            TranscriptDocumentView(sessionID: "contact:" + contactID, presentation: "contact", handle: transcriptHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                SimpleContactPendingStrip(slot: slot)
                    .simpleRoomColumn()
                if let restriction = slot.select("restriction", as: ContactThreadFace.self, { $0?.sendRestriction }) {
                    Text(restriction).font(ShellType.label).foregroundStyle(ShellInk.quiet).simpleRoomColumn().padding(.vertical, NativeAgentSpacing.lg)
                } else {
                    SimpleComposer(thread: contactID, placeholder: "Message \(name)", recipient: name, note: note) { text in
                        await send(text)
                    }
                }
            }
        }
        .faceObservation(.key(.contactThread(contactID)))
    }

    private var linkedChats: some View {
        let sessions = slot.select("linkedSessions", as: ContactThreadFace.self) { $0?.linkedSessions ?? [] }
        return ForEach(sessions, id: \.self) { session in
            Button {
                Task {
                    if await appModel.selectChatSession(id: session, userInitiated: true) {
                        openChat()
                    } else { note = appModel.statusText }
                }
            } label: { SessionTitleLabel(sessionID: session) }
            .buttonStyle(.shellPlain)
        }
    }

    private func send(_ text: String) async -> Bool {
        guard !sending else { return false }
        sending = true
        note = nil
        defer { sending = false }
        do {
            let session = appModel.activeChatSessionId
            transcriptHandle.goToLatest()
            let reply = try await appModel.client.act(.sendContactMessage(
                ContactSendRequest(contact: contactID, text: text, session: session.isEmpty ? nil : session)))
            try reply.checkedContactAcceptance()
            return true
        } catch {
            note = error.localizedDescription
            return false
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

struct SimpleThreadLines: View {
    let slot: FaceSlot
    var body: some View {
        let ids = slot.select("line.ids", as: ContactThreadFace.self) { $0?.lines.map(\.id) ?? [] }
        ForEach(ids, id: \.self) { id in
            SimpleThreadLineRow(slot: slot, id: id)
        }
    }
}

private struct SimpleThreadLineRow: View {
    let slot: FaceSlot
    let id: String

    var body: some View {
        if let line = slot.select("line." + id, as: ContactThreadFace.self, { $0?.lines.first { $0.id == id } }) {
            SimpleTranscriptEntry(speaker: line.speaker, text: line.text, at: line.date).equatable()
        }
    }
}

private struct SimpleContactPendingStrip: View {
    let slot: FaceSlot

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            let waiting = slot.select("waiting.ids", as: ContactThreadFace.self) { $0?.waiting.map(\.id) ?? [] }
            ForEach(waiting, id: \.self) { id in
                SimpleThreadPendingRow(slot: slot, kind: "waiting", id: id)
            }
            let queued = slot.select("queued.ids", as: ContactThreadFace.self) { $0?.queued.map(\.id) ?? [] }
            ForEach(queued, id: \.self) { id in
                SimpleThreadPendingRow(slot: slot, kind: "queued", id: id)
            }
            if let receipt = slot.select("receipt", as: ContactThreadFace.self, { $0?.receipt }) {
                Text(receipt).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
            }
        }
    }
}

struct SimpleThreadPendingRow: View {
    let slot: FaceSlot
    let kind: String
    let id: String

    var body: some View {
        let row = slot.select(kind + "." + id, as: ContactThreadFace.self) { face in
            kind == "waiting" ? face?.waiting.first { $0.id == id } : face?.queued.first { $0.id == id }
        }
        if let row {
            StaticFaceRow(row: row)
            SimpleThreadActions(command: slot.select("command." + id, as: ContactThreadFace.self) { $0?.commands[id] })
        }
    }
}

struct SimpleThreadActions: View {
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
