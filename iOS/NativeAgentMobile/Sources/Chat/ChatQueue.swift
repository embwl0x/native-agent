import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatQueue.swift` | The messages waiting to go, above the words in the box: the next one, what it waits for, and what can be done with each |

struct ChatQueue: View {
    let box: ChatBox
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var client

    var body: some View {
        let turns = ChatSample.isOn ? ChatSample.queue : store.queuedSendsForSelectedSession
        if let next = turns.first {
            let wait = ChatSample.isOn ? nil : client.interruption
            HStack(spacing: 10) {
                Text(queueLabel(next, of: turns.count))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AlivePalette.secondary)
                    .fixedSize()

                VStack(alignment: .leading, spacing: 4) {
                    Text(next.preview)
                        .font(.footnote)
                        .foregroundStyle(AlivePalette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let handed = next.handed, next.text.trimmedNonEmpty != nil {
                        Text(InHand.handedFromPhone(handed).shown).font(.footnote).foregroundStyle(AlivePalette.secondary).lineLimit(1)
                    }
                    if let line = store.queueLine(for: next, wait: wait) {
                        Text(line).font(.caption).foregroundStyle(AlivePalette.secondary)
                        if let update = wait?.update, next.pull == nil, store.canDeliverQueuedSend(next), next.stopped.map(store.needsUser) != true {
                            Link(MacWait.updateTitle, destination: update).font(.caption.weight(.semibold))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Menu {
                    queuedActions(next, title: store.queueActionTitle(for: next), remove: "Remove")
                    if turns.count > 1 {
                        Section(AliveWords.count(turns.count, "message") + " waiting") {
                            ForEach(Array(turns.enumerated().dropFirst()), id: \.element.id) { index, queued in
                                queuedActions(queued, title: "\(store.queueActionTitle(for: queued)): \(queued.preview)",
                                              remove: "Remove \(index + 1): \(queued.preview)")
                                if let line = store.queueLine(for: queued, wait: wait) { Text(line) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AlivePalette.text)
                        .frame(width: 30, height: 30)
                        .background(AlivePalette.fill, in: Circle())
                        .overlay(Circle().strokeBorder(AlivePalette.rim, lineWidth: 1))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Queued message actions")
            }
            .padding(.leading, 12)
            .padding(.trailing, 0)
            .padding(.bottom, NativeAgentSpacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Send-next queue, \(turns.count) queued")
        }
    }

    @ViewBuilder private func queuedActions(_ send: OutgoingSend, title: String, remove: String) -> some View {
        if send.withdrawal == .failed {
            Button("Retry save") { store.retryWithdrawal(send.id) }
        } else if send.withdrawal == nil && !send.isHeldBack {
            Button {
                if store.belongsElsewhere(send) {
                    store.submitSavedSendToCurrentPairing(send.id, from: box, client: client) { transcript.goToLatest() }
                } else if store.sendQueuedNow(send.id) { transcript.goToLatest() }
            } label: { Label(title, systemImage: "arrow.up") }
            Button(role: .destructive) { store.removeQueuedSend(send.id) } label: { Label(remove, systemImage: "xmark") }
        }
        if !send.text.isEmpty {
            Button { UIPasteboard.general.string = send.text } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
    }

    private func queueLabel(_ next: OutgoingSend, of count: Int) -> String {
        if next.withdrawal == .failed { return "Save failed" }
        if next.pull == .away { return "Removing…" }
        if next.withdrawal == .saving { return "Stopping…" }
        if store.belongsElsewhere(next) { return next.pairingFingerprint.isEmpty ? "Saved" : "Earlier pairing" }
        if next.pull == .aside { return "Stopping…" }
        if next.isSetDown { return "Not sent" }
        return count > 1 ? "Next of \(count)" : "Next"
    }
}
