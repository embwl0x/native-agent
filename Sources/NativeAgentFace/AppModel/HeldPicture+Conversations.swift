import Foundation
import NativeAgentShared
// Blueprint: | `HeldPicture+Conversations.swift` | The conversations this window holds (`HeldConversation`): the chosen one and the nearest sharing one concurrent read per missing conversation, those lately open kept in memory until the Mac asks for it back, the rest on disk, a listed one's file kept and an emptied one's removed |

extension HeldPicture {
    private static let inMind = 12

    @discardableResult
    func conversation(_ session: String) -> HeldConversation {
        if let held = conversations[session] { return held }
        let held = hold(session, nil)
        if hasPicture(session), let files { held.read(from: files) }
        return held
    }

    func readAhead(_ sessions: [String]) async {
        for session in sessions where conversations[session] == nil && listed.contains(session) {
            guard !MemoryPressureSense.isShort else { return }
            await conversation(session).reading?.value
        }
    }

    func keep(_ next: HeldConversation.Kept?, of session: String) {
        guard let files, listed.contains(session) else { return }
        put(next.map { .value($0) } ?? .gone, at: files.paths.conversation(session))
    }

    func trimPicture() {
        let active = model?.activeChatSessionId
        let short = MemoryPressureSense.isShort, owing = drawn?.owing ?? []
        let resting = conversations.values.filter { held in
            !held.isRead && held.session != active && !owing.contains(WindowPicture.name(held.session))
                && (held.unfinished.isEmpty || listed.contains(held.session))
        }
        let leaving = short ? resting[...] : resting.sorted { $0.left < $1.left }.prefix(max(0, conversations.count - Self.inMind))
        for held in leaving { conversations[held.session] = nil }
        if short {
            let open = Set(openPages.map(WindowPicture.name))
            pages.faces = pages.faces.filter { open.contains($0.key) || pages.reading.contains($0.key) || owing.contains($0.key) }
            pages.kept = pages.kept.filter { open.contains($0.key) || owing.contains($0.key) }
        }
        if !short { letPagesGo() }
    }

    func letPagesGo() {
        let press = press, held = Set(conversations.keys)
        Task { await press.forgetSessions(except: held) }
    }

    func hold(_ session: String, _ file: HeldConversation.Kept?) -> HeldConversation {
        let held = HeldConversation(session, kept: file, in: self)
        conversations[session] = held
        return held
    }
}
