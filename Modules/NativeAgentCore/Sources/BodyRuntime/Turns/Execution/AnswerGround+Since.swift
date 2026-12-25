import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AnswerGround+Since.swift` | `SinceAnswer`: the quiet line under each answer that stood on a session of another agent which has ended since or needs the user, until a later turn there was told of it, read from where that session stands now, with the agent's page a press opens |

public struct SinceAnswer: Equatable, Sendable {
    public let message: String
    public let words: String
    public let link: String
}

extension NativeAgentEngine {
    @concurrent public func sinceAnswers(in session: String) async -> [SinceAnswer] {
        guard let held = try? await AnswerGround.held(in: session, dataRoot: dataRoot).filter({ $0.ground.thing.session != nil }), !held.isEmpty else { return [] }
        let presences = await Presences.at(dataRoot).known().presences, now = Date()
        var ended: [(message: String, peer: String, words: [String])] = []
        for one in held {
            guard let message = one.answer.savedMessageID, let here = presences.first(where: { $0.session == one.ground.thing.session }),
                  let stop = here.stop, let at = here.stopped, !one.last.thing.holds(at) else { continue }
            let words = here.name + " " + stop.rawValue + (stop == .asks ? "" : " " + AnswerGround.when(at, at: now))
            if let place = ended.firstIndex(where: { $0.message == message }) { ended[place].words.append(words) } else { ended.append((message, here.peer, [words])) }
        }
        return ended.map {
            SinceAnswer(message: $0.message, words: "Since then: " + $0.words.prefix(3).joined(separator: ", ") + ".", link: "page:home/agent/" + $0.peer)
        }
    }

    @concurrent public func sessionsMoved() async -> AsyncStream<Void> { await Presences.at(dataRoot).changes() }
}
