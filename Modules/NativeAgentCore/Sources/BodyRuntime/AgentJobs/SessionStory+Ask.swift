import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `SessionStory+Ask.swift` | The ask a head read reached, passed privately from that call to its account and back into the next read of that peer and session, with the earlier exchange when the head changed |

extension SessionStory {
    struct Ask: DoorAnswer, TurnPart {
        static let unset: Ask? = nil
        let agent: String
        let session: String
        let id: String
        let offset: UInt64?
        let through: String
        var compared: String?

        var address: String { agent + ":" + session }
        var key: String { address + ":" + id }
        var json: JSONValue? { (try? fields()).map(JSONValue.object) }

        static func saved(_ value: JSONValue?) -> Ask? {
            guard let ask = try? value?.decoded(as: Ask.self), ask.agent.hasPrefix("peer:"), ask.agent.count > 5,
                  identifier(.string(ask.session)) == ask.session, identifier(.string(ask.id)) == ask.id,
                  let mark = try? Position(.string(ask.through), session: ask.session) else { return nil }
            if let compared = ask.compared, identifier(.string(compared)) != compared || compared == ask.id { return nil }
            if let offset = ask.offset {
                guard let end = UInt64(mark.anchor), offset < end else { return nil }
            } else if identifier(.string(mark.anchor)) != ask.id { return nil }
            return ask
        }
    }

    final class Looks: TurnPart, Sendable {
        static let unset: Looks? = nil
        let turnID: String
        private let heads = Mutex<[String: Ask]>([:])

        init(_ turn: String) { turnID = turn }

        func remember(_ ask: Ask, initial: Bool = false, following: Ask? = nil) {
            heads.withLock { held in
                if let current = held[ask.address] {
                    if initial { return }
                    if let following, current.through != following.through { return }
                }
                held[ask.address] = ask
            }
        }

        func previous(_ address: String) -> Ask? { heads.withLock { $0[address] } }
    }

    struct Reading: Sendable {
        let session: String
        let agent: String
        let previous: Ask?
        private let steps: ChatToolDispatchTracer.ActSteps

        init?(_ turn: Turn, action: String, input: Fields, session: String, agent: String) {
            guard follows(action, input), !turn[FileChanges.self], turn.doorPreview == nil,
                  let steps = turn[ChatToolDispatchTracer.ActSteps.self], steps.turnID == turn.id, steps.id == turn.act else { return nil }
            self.steps = steps
            self.agent = agent
            self.session = session
            let looks = turn[Looks.self]
            let earlier = turn[Ask.self] ?? (looks?.turnID == turn.id ? looks?.previous(agent + ":" + session) : nil)
            if let earlier, earlier.agent == agent, earlier.session == session,
               (earlier.offset != nil) == (action == "claude.read"),
               input["since"] == nil || input["since"] == .string(earlier.through) {
                previous = earlier
            } else { previous = nil }
        }

        func reached(_ page: Page, through: String?) {
            guard let through else { return }
            let ask: Ask
            if let head = page.head {
                ask = Ask(agent: agent, session: session, id: head.id, offset: head.offset, through: through,
                          compared: page.earlierAsk == nil ? nil : previous?.id)
            } else if let previous, page.rows.isEmpty, through == previous.through {
                ask = Ask(agent: agent, session: session, id: previous.id, offset: previous.offset, through: through, compared: nil)
            } else { return }
            steps.ask.withLock { $0 = ask }
        }
    }
}
