import NativeAgentShared
import UIKit
// Blueprint: | `PhoneRoom+Places.swift` | Going to a place from anywhere: a link in a page, an alert, a card, the Lock Screen or a launch, each to the conversation, the thing it names, or plain words when only the Mac has it |

extension PhoneRoom {
    var router: FaceRouter { FaceRouter { PhoneRoom.shared.follow($0) } }

    func follow(_ link: String) -> String? {
        switch PhoneReach.place(link) {
        case .conversation(let chat): converse(chat)
        case .asked(let destination): PhoneDestinations.shared.open(destination)
        case .thing(let thing): open(thing)
        case .outside(let url): UIApplication.shared.open(url)
        case .onMac(let words): return words
        }
        return nil
    }

    func converse(_ chat: NotifiedChat? = nil) {
        if let chat { notified = chat }
        toConversation()
    }

    func follow(_ move: PhoneDestinations.Move) {
        let destinations = PhoneDestinations.shared
        switch move.step {
        case .hold:
            guard iCloudSyncEngine.shared.pairingStore?.material == .removed, !destinations.hasShownWait else { return }
            destinations.showedWait()
            SystemToastCenter.shared.push(info: "Pair this iPhone with your Mac to open that.")
            return
        case .reading: return
        case .wait:
            guard !destinations.hasShownWait else { return }
            destinations.showedWait()
            SystemToastCenter.shared.push(info: "That hasn't reached this iPhone yet. It opens when your Mac sends it.")
            return
        case .page(let screen):
            guard let thing = Self.thing(screen: screen) else {
                converse()
                break
            }
            return open(thing) { destinations.arrived(move.id) }
        case .chat(let session, let message):
            converse(NotifiedChat(session: session, message: message, destination: move.id))
            guard message == nil, ChatStore.shared.shownSessionID == session else { return }
        case .ask(let id):
            return toConversation {
                destinations.arrived(move.id)
                Task { await PhoneRequests.shared.open(id) }
            }
        case .desk(let destination): return open(PhoneThing(.page(destination))) { destinations.arrived(move.id) }
        case .inbox(let destination):
            guard destinations.hasShownWait else {
                return open(PhoneThing(.page(destination))) { destinations.arrived(move.id) }
            }
            SystemToastCenter.shared.push(info: "What you opened has arrived. It's in your Inbox.")
        case .ended(let words): SystemToastCenter.shared.push(info: words)
        }
        destinations.arrived(move.id)
    }

    func open(screen: String) {
        if let thing = Self.thing(screen: screen) { open(thing) } else { converse() }
    }

    private static func thing(screen: String) -> PhoneThing? {
        switch screen.lowercased() {
        case "", "chat": nil
        case "memory", "memories": PhoneThing(.page(.page("memories")))
        case "approvals", "inbox": PhoneThing(.page(.page("inbox")))
        case "desk", "table": PhoneThing(.table(nil))
        case "settings", "control": PhoneThing(.settings(connection: false))
        case "diagnostics": PhoneThing(.tool(.diagnostics))
        case "agent", "skills", "more", "advanced", "mac_integration", "macintegration", "mac-integration": PhoneThing(.agent)
        default: PhoneThing(.page(.page("today")))
        }
    }
}
