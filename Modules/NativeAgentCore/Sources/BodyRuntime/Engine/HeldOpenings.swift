import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `HeldOpenings.swift` | `HeldOpenings`: one opening held for each conversation someone is writing in, from their first key or first sound at any door. It brings the conversation to now, has the moment's reads stand ready, opens the way to the provider and finds memories for the words as they settle, each kept by its own owner, so the turn takes them up and does again only what the final words changed. It records nothing, acts on nothing and says nothing (what the words name is told only to the window they are written in, by `NamedThing`), and ends when the draft is gone or its conversation is sent to, cleared or archived |

public actor HeldOpenings {
    private struct Held {
        let id = UUID()
        var words = ""
        var reading: Task<Void, Never>?
    }

    private let engine: NativeAgentEngine.Reference
    private var held: [String: Held] = [:]

    init(engine: NativeAgentEngine.Reference) { self.engine = engine }

    @discardableResult
    public func hold(_ words: String?, in session: String, surface: String) -> UUID? {
        guard let words, NativeAgentChatSessionID.isSafePathComponent(session) else {
            end(in: session)
            return nil
        }
        var opening = held[session] ?? Held()
        opening.words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if opening.reading == nil {
            opening.reading = Task(priority: .userInitiated) { [id = opening.id] in await read(session, id, surface: surface) }
        }
        held[session] = opening
        return opening.id
    }

    public func end(_ opening: UUID, in session: String) {
        if held[session]?.id == opening { end(in: session) }
    }

    public func end(in session: String) {
        held.removeValue(forKey: session)?.reading?.cancel()
    }

    public func lapse() {
        for opening in held.values { opening.reading?.cancel() }
        held.removeAll()
    }

    private func read(_ session: String, _ id: UUID, surface: String) async {
        guard let owner = try? engine.resolve() else {
            held[session] = nil
            return
        }
        let runner = owner.chatClient(profile: .mac)
        let atUsersDoor = (try? SessionConversation.checkedIsHelper(session, dataRoot: owner.dataRoot)) == false
        if atUsersDoor { connect(runner, surface: surface) }
        await TurnTraceContext.$bus.withValue(TurnTraceBus.silent) {
            async let moment: Void = atUsersDoor ? runner.engine.standReady(surface: surface) : ()
            var found: String?
            while let words = self.words(session, id), words != found {
                found = words
                let laid = try? await LaidHistories.stand(session, reader: runner.history)
                if atUsersDoor, !words.isEmpty, self.words(session, id) == words { await runner.engine.findAhead(words, after: laid, in: session) }
                await moment
            }
            if held[session]?.id == id { held[session]?.reading = nil }
        }
    }

    private func words(_ session: String, _ id: UUID) -> String? {
        guard !Task.isCancelled, let opening = held[session], opening.id == id else { return nil }
        return opening.words
    }

    private func connect(_ runner: TurnRunner, surface: String) {
        var call = LLMCall(turn: nil, surface: surface, purpose: "opening")
        call.preview = true
        Task { [call] in await runner.llm.openConnection(call: call) }
    }
}
