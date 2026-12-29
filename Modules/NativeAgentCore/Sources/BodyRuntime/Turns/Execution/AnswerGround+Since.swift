import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AnswerGround+Since.swift` | `SinceAnswer`: one line per peer under an answer, with a change for the same ask or a different head, opening that peer |

public struct SinceAnswer: Equatable, Sendable {
    public let message: String
    public let words: String
    public let link: String
}

extension NativeAgentEngine {
    @concurrent public func sinceAnswers(in session: String) async -> [SinceAnswer] {
        guard let held = try? await AnswerGround.held(in: session, dataRoot: dataRoot).filter({ $0.ground.thing.session != nil }), !held.isEmpty else { return [] }
        let presences = await Presences.at(dataRoot).work(refresh: false).presences, now = Date()
        var lines: [SinceAnswer] = []
        for one in held {
            guard let message = one.answer.savedMessageID, let session = one.ground.thing.session else { continue }
            let ask = one.ground.ask
            let matches = presences.filter { $0.session == session && (ask == nil || $0.agent == ask?.agent) }
            guard matches.count == 1, let here = matches.first else { continue }
            let link = "page:home/agent/" + here.peer
            let change: String?
            if let ask, here.exchange.id != ask.id {
                if here.exchange.id != nil, let at = here.exchange.askedAt, !one.last.thing.holds(at) {
                    change = "started a different request " + AnswerGround.when(at, at: now)
                } else { change = nil }
            } else if let stop = here.stop, let at = here.stopped, !one.last.thing.holds(at) {
                change = stop.rawValue + (stop == .asks ? "" : " " + AnswerGround.when(at, at: now))
            } else { change = nil }
            guard ask != nil || change != nil else { continue }
            let words = change.map { "Since then: " + here.name + " " + $0 + "." } ?? "I checked " + here.name + "."
            let line = SinceAnswer(message: message, words: words, link: link)
            if let index = lines.firstIndex(where: { $0.message == message && $0.link == link }) {
                if change != nil { lines[index] = line }
            } else { lines.append(line) }
        }
        return lines
    }

    @concurrent public func sessionsMoved() async -> AsyncStream<Void> { await Presences.at(dataRoot).changes() }
}
