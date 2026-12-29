import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneSearchHit.swift` | The dated message or file found on this phone, opened from the very record that matched, over the conversation that stays where it was |

private extension ShelfHit {
    var made: MadeThing? {
        attachment.map { MadeThing(conversation: line.conversation, message: line.id.uuidString, attachment: $0) }
    }

    @MainActor var speaker: String {
        line.isUser ? "You" : iCloudSyncEngine.shared.displayName(fallback: "Agent")
    }
}

struct PhoneSearchLine: View {
    let hit: ShelfHit
    let title: String?
    @State private var referenceOnly = false

    var body: some View {
        let bytes = hit.file?.said.bytes ?? hit.attachment?.byteSize
        let size = bytes.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) : nil }
        let details = [referenceOnly ? "Reference only on this \(PhoneDevice.name)" : nil, hit.speaker, size, title]
        PhoneDrawerLine(title: hit.excerpt, detail: details.compactMap { $0 }.joined(separator: " · "),
                        symbol: hit.made?.symbol ?? "text.bubble", value: hit.line.date.formatted(date: .abbreviated, time: .omitted))
            .task(id: hit.file) {
                guard let made = hit.made, let held = PhoneHand.shared.hold, let pairing = AgentNameCache.fingerprint(held.secret) else { return }
                let local = await MadeShelf.shared.held(made, pairing: pairing, opening: false, source: .captured(hit.file))
                let cached = hit.file.flatMap { ConversationFiles.cached($0, in: held.zone) }
                referenceOnly = local == nil && cached.map { FileManager.default.fileExists(atPath: $0.path) } != true
            }
    }
}

struct PhoneSearchHit: View {
    let hit: ShelfHit

    var body: some View {
        if PhoneHand.shared.hold?.zone != hit.line.zone {
            Text("I don’t have this conversation on this \(PhoneDevice.name) anymore.")
        } else if let made = hit.made {
            MadeThingView(thing: made, preview: hit.attachment, shown: nil, source: .captured(hit.file))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                    Text(hit.speaker + " · " + hit.line.date.formatted()).font(.footnote).foregroundStyle(AlivePalette.secondary)
                    Text(hit.line.text).textSelection(.enabled)
                    ForEach(hit.line.attachments) { attachment in
                        let file = hit.line.hit(for: attachment)
                        PhoneOpens(PhoneThing(.hit(file))) { PhoneSearchLine(hit: file, title: nil) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(NativeAgentSpacing.lg)
            }
            .navigationTitle(ConversationShelf.shared.sessions.first { $0.id == hit.line.conversation }?.displayTitle ?? "Message")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
