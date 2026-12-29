import NativeAgentShared
import SwiftUI
import UIKit
import UniformTypeIdentifiers
// Blueprint: | `PhoneRecentThings.swift` | What the agent made or sent lately and what the user opened on this phone, newest first, small; touched, each fills the screen from where it stands |

struct PhoneRecent: Identifiable, Equatable {
    let thing: MadeThing
    let preview: ChatAttachmentSummary?
    let at: Date

    var id: MadeThing.Subject { thing.subject }

    @MainActor static var rooms: Set<String> {
        let selected = [ChatStore.shared.shownSessionID, PhoneRoom.mainConversation].compactMap { $0 }
        return Set(selected + ConversationShelf.shared.conversations.prefix(6).map(\.id))
    }

    @MainActor static func gather(in selected: Set<String>, opened: [MadeShelf.Held]) -> [PhoneRecent]? {
        guard selected == rooms else { return nil }
        var found: [MadeThing.Subject: PhoneRecent] = [:]
        for conversation in selected {
            guard let room = ConversationShelf.shared.loadedRoom(conversation) else { return nil }
            for message in room.messages + room.untaken where message.role == .assistant {
                for attachment in message.attachments {
                    let thing = MadeThing(conversation: conversation, message: message.id.uuidString, attachment: attachment)
                    guard UTType(filenameExtension: thing.type)?.conforms(to: .audio) != true, let at = message.at else { continue }
                    found[thing.subject] = PhoneRecent(thing: thing, preview: attachment, at: at)
                }
            }
        }
        for held in opened {
            let known = found[held.thing.subject]
            found[held.thing.subject] = PhoneRecent(thing: known?.thing ?? held.thing, preview: known?.preview,
                                                   at: max(known?.at ?? held.opened, held.opened))
        }
        return found.values.sorted { $0.at > $1.at }
    }
}

struct PhoneRecentTile: View {
    let recent: PhoneRecent
    @State private var picture: UIImage?
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 116

    var body: some View {
        PhoneOpens(PhoneThing(.made(recent.thing, recent.preview, shown: picture))) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                ZStack {
                    RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous).fill(AlivePalette.softFill)
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFill()
                    } else {
                        Image(systemName: recent.thing.symbol).font(.title2).foregroundStyle(AlivePalette.secondary)
                    }
                }
                .frame(width: width, height: width * 0.8)
                .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
                Text(recent.thing.title).font(.footnote).foregroundStyle(AlivePalette.text).lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
        }
        .accessibilityLabel(recent.thing.title)
        .task(id: recent) {
            picture = nil
            let image = await MadeThumbnail.image(recent.thing, preview: recent.preview)
            if !Task.isCancelled { picture = image }
        }
    }
}
