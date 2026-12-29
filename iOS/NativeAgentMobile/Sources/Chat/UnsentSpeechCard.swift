import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `UnsentSpeechCard.swift` | One message that was not sent, above the composer: the reason, its editable words, Send and Discard |

struct UnsentSpeechCard: View {
    let spoken: UnsentSpeech
    let isReady: Bool
    var isElsewhere = false
    let edit: @MainActor @Sendable (String) -> Void
    let send: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isElsewhere ? "Not sent. These words were for an earlier pairing. Copy them to use them here." : "Not sent. \(spoken.reason)")
                .font(.caption)
                .foregroundStyle(AlivePalette.secondary)
            if let draft = spoken.draft {
                if let held = draft.inHand { Label(held.shown, systemImage: held.kind.symbol).lineLimit(1) }
                if !draft.text.isEmpty { Text(draft.text).lineLimit(3) }
                ForEach(draft.attachments) { file in Label(file.name ?? "Attachment", systemImage: "paperclip") }
            }
            TextField("Message", text: Binding(get: { spoken.text }, set: edit), axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
            HStack(spacing: 20) {
                Spacer()
                Button("Discard", role: .destructive, action: discard)
                if isElsewhere {
                    Button("Copy") { UIPasteboard.general.string = spoken.text }
                } else {
                    Button("Send", action: send)
                        .disabled(!isReady || (spoken.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && spoken.draft?.attachments.isEmpty != false))
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message that was not sent")
    }
}
