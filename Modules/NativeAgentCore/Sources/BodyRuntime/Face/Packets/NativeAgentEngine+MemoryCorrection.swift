import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+MemoryCorrection.swift` | A correction made on the memory itself: the user's sentence or edited copy sent as their own message in the conversation the window has open, where the agent weighs it as any correction; the message it went in, kept on the memory's metadata and shown while the memory still says what it was sent about; and where a memory stands (what replaced it, a correction waiting for the user, one the user sent) |

extension NativeAgentEngine {
    static let correctAction = "memory.correct"

    @MainActor func correctMemory(_ call: PartFace.Call, tap: PartFaces.Tap) async throws -> FaceActOutcome {
        guard tap.door == "mac", tap.decided, let id = call.args["id"]?.stringValue else {
            throw PartCallError(code: "other_door", message: "A memory is corrected by the user on the Mac; nothing was sent.")
        }
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        guard let stored = try await storage.memory(id: id) else { throw Self.memoryGone }
        guard stored.isHeld() else { throw Self.memoryPast }
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let held = ContextSecretContentPolicy.redactedFragment(stored.content)
        let shown = ContextSecretContentPolicy.redactedFragment(stored.wording)
        let revision = try StableHash.sortedJSONSHA256(shown)
        try tap.checkFormRevision(revision)
        let wrong = trimmed(call.args["wrong"]?.stringValue ?? "")
        let copy = trimmed(call.args["words"]?.stringValue ?? "")
        let rewritten = !copy.isEmpty && copy != trimmed(held)
        guard !wrong.isEmpty || rewritten else {
            return FaceActOutcome(failure: WireFailure(code: "invalid_form_values", message: "Say what's wrong, or change the words.",
                cause: nil, effects: .none, fields: ["wrong": "Say what's wrong, or change the words below."]), effects: .none)
        }
        var text = """
            Correct what you remember. The memory (id \(id)) says:

            "\(shown)"

            What's actually true:
            """
        if !wrong.isEmpty { text += "\n" + wrong }
        if rewritten { text += (wrong.isEmpty ? "\n" : "\n\nIt should say:\n") + copy }
        let session = try await askedConversation(tap)
        let message = UUID().uuidString
        switch try await faceActs.handle(.send(.init(session: session, text: text, attachments: [], expectedSelection: nil,
                                                     options: .init(hideUserBubble: false), messageID: message))) {
        case .accepted, .committed: break
        case .refused(let failure), .failed(let failure): throw failure
        default: throw PartCallError(code: "correction_not_accepted", message: "The conversation did not take this correction; nothing was sent.")
        }
        let committed = ["wrong", "words"].map { FaceCommittedField(id: $0, value: call.args[$0]) }
        do {
            try await storage.noteCorrection(.init(session: session, message: message, at: NativeTimestampFormat.fractionalZulu(Date()),
                                                   words: revision), on: id)
        } catch {
            return FaceActOutcome(words: "Sent. This memory can't show it: " + error.localizedDescription, effects: .known, accepted: true, committed: committed)
        }
        return FaceActOutcome(words: "Sent.", effects: .known, accepted: true, committed: committed)
    }

    func memoryStanding(_ stored: StoredMemory, storage: MemoryStorage) async throws -> [PartFace.Row] {
        guard stored.isHeld() else {
            let at = stored.metadata?.objectValue?["corrected_at"]?.stringValue
            switch try await storage.replacement(of: stored) {
            case .held(let now)?:
                return [.init(id: "corrected", title: "I corrected this. What I keep now",
                              detail: TodayWords.line(ContextSecretContentPolicy.redactedFragment(now.wording), limit: 160), at: at, tone: .done,
                              open: MemoriesFaceTarget.memory(now.id).link)]
            case .gone?: return [.init(id: "corrected", title: "I corrected this, and let go of what replaced it.", at: at, tone: .quiet)]
            case .past?, nil: return [.init(id: "past", title: "I don't go by this any more.", at: at, tone: .quiet)]
            }
        }
        var rows = try await storage.proposals(replacing: stored.id).map { proposal in
            PartFace.Row(id: MemoriesFaceTarget.proposal(proposal.id).row, title: "A correction is waiting for you",
                         detail: TodayWords.line(ContextSecretContentPolicy.redactedFragment(proposal.wording), limit: 160), at: proposal.stagedAt,
                         tone: .attention, open: MemoriesFaceTarget.proposal(proposal.id).link, actions: Self.reviewLevers(proposal.id))
        }
        if let sent = MemoryCorrectionSent(in: stored.metadata),
           try StableHash.sortedJSONSHA256(ContextSecretContentPolicy.redactedFragment(stored.wording)) == sent.words {
            rows.append(.init(id: "sent", title: "You sent a correction", at: sent.at, open: "message:" + sent.session + "/" + sent.message))
        }
        let ended = MindCore.MemoryRecord(stored: stored).hasEnded(), broke = ended ? nil : MemoryEnding.broke(in: stored.metadata)
        if ended || broke != nil {
            let came = broke ?? MemoryEnding.fromTheWorld(in: stored.metadata)
            let quote = (came?.words ?? MemoryEnding.words(in: stored.metadata)).map { "\u{201C}" + ContextSecretContentPolicy.redactedFragment($0) + "\u{201D}" }
            let who = came?.who.map { ContextSecretContentPolicy.redactedFragment($0) + ": " } ?? ""
            rows.append(.init(id: "ended", title: ended ? "This is over" : "Something changed this", detail: quote.map { who + $0 },
                at: ended ? stored.validTo : broke.map { NativeTimestampFormat.fractionalZulu($0.at) }, tone: .quiet,
                open: came?.open.flatMap { PartFace.isLink($0) ? $0 : nil }, actions: [.init(id: "takeback", label: "Take back",
                    call: .init("memory.rewrite", ["id": .string(stored.id), "restore": .bool(true)]))]))
        }
        return rows
    }
}
