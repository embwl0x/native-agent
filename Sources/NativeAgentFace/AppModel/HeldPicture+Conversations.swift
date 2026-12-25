import Foundation
import NativeAgentShared
// Blueprint: | `HeldPicture+Conversations.swift` | The conversations this window holds (`HeldConversation`): the one asked for from memory or its file, the nearest read ahead, those lately open kept in memory until the Mac asks for it back, the rest on disk, a listed one's file kept and an emptied one's removed |

extension HeldPicture {
    private static let inMind = 12

    func conversation(_ session: String) -> HeldConversation {
        if let held = conversations[session] { return held }
        let file = listed.contains(session) ? files.flatMap { $0.read(HeldConversation.Kept.self, at: $0.paths.conversation(session)) } : nil
        return hold(session, file)
    }

    func readAhead(_ sessions: [String]) async {
        guard let files else { return }
        for session in sessions where conversations[session] == nil {
            guard !MemoryPressureSense.isShort else { return }
            guard let file = await files.reading(HeldConversation.Kept.self, at: files.paths.conversation(session)),
                  !MemoryPressureSense.isShort, listed.contains(session), conversations[session] == nil else { continue }
            hold(session, file)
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

    @discardableResult
    private func hold(_ session: String, _ file: HeldConversation.Kept?) -> HeldConversation {
        let held = HeldConversation(session, kept: file?.conversation == session ? file : nil, in: self)
        conversations[session] = held
        return held
    }
}
