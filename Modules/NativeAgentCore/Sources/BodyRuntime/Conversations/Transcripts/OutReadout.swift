import Foundation
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `OutReadout.swift` | `OutReadout`: what is out right now, the Desk's own reading and the messages still waiting for an answer watched together, with their reading state, and the one line of it the Mac face shows as presence, with the place its words were said |

@MainActor @Observable
public final class OutReadout {
    public private(set) var out = WhatIsOut()
    @ObservationIgnored private var watching: Task<Void, Never>?

    nonisolated init() {}

    func start(_ engine: NativeAgentEngine) {
        guard watching == nil else { return }
        engine.contactThreads.start()
        let desk = engine.desk, contacts = engine.contactThreads, counts = engine.countsFeed, transcripts = engine.transcripts
        watching = Task { [weak self] in
            async let loading = desk.loadPage()
            var shown: Presence?
            let changes = Observations { desk.page.out.with(contacts) }
            for await next in changes {
                guard !Task.isCancelled, let self else { return }
                self.out = next
                let presence = Self.presence(next)
                guard shown != presence else { continue }
                shown = presence
                var face = PresenceFace(line: presence.line, link: presence.link)
                if let item = presence.item { face.link = await Self.link(to: item, in: transcripts) }
                await counts.updatePresence(face)
            }
            _ = await loading
        }
    }

    private struct Presence: Equatable {
        let line: String
        var link: String?
        var item: WhatIsOut.Item?
    }

    private static func presence(_ out: WhatIsOut) -> Presence {
        if let notice = out.notice {
            if case .unavailable(let failure) = out.state, failure.code == "open_work_unavailable" {
                return Presence(line: notice, link: "page:desk")
            }
            return Presence(line: notice)
        }
        let open = out.counted.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        guard let first = open.first else {
            return Presence(line: out.inHand?.stands ?? "Here", link: out.inHand?.link)
        }
        let due = first.due.map { WhatIsOut.when($0, at: Date()) }
        let line = open.count == 1 ? (due.map { "Next " + $0 } ?? first.stands) + " · " + first.title
            : "\(open.count.formatted()) things out" + (due.map { " · next " + $0 } ?? "")
        return Presence(line: line, item: first)
    }

    private static func link(to item: WhatIsOut.Item, in transcripts: TranscriptsFacade) async -> String {
        guard let session = item.session, let turn = item.turn, let quote = item.quote,
              let message = try? await transcripts.message(saying: quote, turn: turn, in: session) else { return item.link }
        return "message:" + session + "/" + message
    }
}

extension TranscriptsFacade {
    nonisolated func message(saying quote: String, turn: String, in session: String) async throws -> String? {
        let said = try await savedMessages(in: session) { $0.role == "assistant" && $0.facts["turnTraceId"] == .string(turn) }
        return said.first { OpenWords.says(quote, $0.content) }?.id
    }
}
