import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `WritingNotes.swift` | `WritingNotes`: tells the body that the user is writing in a conversation, at the first key or the first sound, then the words each time they rest, and that the draft is gone once it is empty, sent or left; and holds the one thing the body says the words name (`named`), for the card, only while the draft still says that name. A note is only that: nothing waits for its answer and one that is lost costs nothing |

@MainActor
@Observable
final class WritingNotes {
    private struct Draft {
        var words = ""
        var resting: Task<Void, Never>?
        let reads = LatestRead()
    }

    private static let rest = Duration.milliseconds(350)
    private(set) var named: [String: NamedThingFace] = [:]
    @ObservationIgnored private let client: PipeFaceClient
    @ObservationIgnored private var drafts: [String: Draft] = [:]

    init(client: PipeFaceClient) { self.client = client }

    func changed(_ draft: ChatComposerDraft) {
        let session = draft.sessionId, words = draft.text
        guard draft.isHeard else { return left(session) }
        guard !session.isEmpty else { return }
        var held = drafts[session] ?? Draft()
        if held.resting == nil { note(session, "", held.reads) }
        held.resting?.cancel()
        held.words = words
        held.resting = Task { [weak self, reads = held.reads] in
            do { try await Task.sleep(for: Self.rest) } catch { return }
            self?.note(session, words, reads)
        }
        drafts[session] = held
        stand(named[session], in: session)
    }

    func left(_ session: String) {
        guard let held = drafts.removeValue(forKey: session) else { return }
        held.resting?.cancel()
        stand(nil, in: session)
        Task { [client] in _ = try? await client.act(.writing(session: session, words: nil)) }
    }

    private func note(_ session: String, _ words: String, _ reads: LatestRead) {
        let ticket = reads.begin()
        Task { [weak self, client] in
            defer { reads.retire(ticket) }
            guard case .named(let thing)? = try? await client.act(.writing(session: session, words: words)),
                  let self, drafts[session]?.reads === reads else { return }
            reads.publish(ticket) { self.stand(thing, in: session) }
        }
    }

    private func stand(_ thing: NamedThingFace?, in session: String) {
        let stands = thing.flatMap { thing in drafts[session].flatMap { $0.words.ranges(naming: thing.name).isEmpty ? nil : thing } }
        guard named[session] != stands else { return }
        NativeAgentMotion.show(.changed) { named[session] = stands }
    }
}
