import NativeAgentShared
import SwiftUI
// Blueprint: | `SimpleThreadLines.swift` | A helper's thread line by line, each message of ours with what became of it, the user's own messages on their way or refused standing where the thread stood when they went, until the thread has their line |

struct SimpleThreadLines: View {
    @Environment(AppModel.self) private var appModel
    let slot: FaceSlot
    let place: String
    let openRun: (String) -> Void

    var body: some View {
        let ids = slot.select("line.ids", as: ContactThreadFace.self) { $0?.lines.map(\.id) ?? [] }
        let known = Set(ids)
        let ready = slot.select("state", as: ContactThreadFace.self) { $0?.state } == .ready
        let sent = Dictionary(grouping: appModel.chatSent[place] ?? []) { message -> String in
            if known.contains(message.id) { return message.id }
            guard let anchor = appModel.sentAnchor(message.id, known: ready ? known : nil) else { return ids.last ?? "" }
            return ids.last { anchor.contains($0) } ?? ""
        }
        ForEach([""] + ids, id: \.self) { id in
            if !id.isEmpty { SimpleThreadLineRow(slot: slot, id: id, openRun: openRun) }
            ForEach(sent[id] ?? []) { SimpleSentLine(message: $0, saved: $0.id == id) }
        }
    }
}

private struct SimpleThreadLineRow: View {
    let slot: FaceSlot
    let id: String
    let openRun: (String) -> Void

    var body: some View {
        if let line = slot.select("line." + id, as: ContactThreadFace.self, { $0?.lines.first { $0.id == id } }) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                SimpleTranscriptEntry(speaker: line.speaker, text: line.text, at: line.date).equatable()
                if let entry = line.helperEntry {
                    Button("Open run") { openRun(entry) }.buttonStyle(.shellPlain).font(ShellType.label)
                }
                if let standing = line.standing { SimpleMessageStanding(standing: standing) }
            }
        }
    }
}

private struct SimpleSentLine: View {
    @Environment(AppModel.self) private var appModel
    let message: SentMessage
    let saved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if !saved { SimpleTranscriptEntry(speaker: "You", text: message.text, at: message.submittedAt).equatable() }
            if let hold = message.held {
                SentMessageFoot(hold: hold) { appModel.resolveSent(message.id, by: $0) }
            }
        }
        .onChange(of: saved && message.standing == .accepted, initial: true) { _, stands in
            if stands { appModel.sentStands([message.id]) }
        }
    }
}
