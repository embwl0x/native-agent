import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Presence+Exchange.swift` | The two ends of one request, its handoffs and proof a commission holds this turn |

extension Presence {
    struct Exchange: Sendable, Equatable {
        var id: String?
        var reply: String?
        var askedAt: Date?
        var writtenAt: Date?
        var endedAt: Date?
        var by: String?
        var client: String?
        var relay: String?
        var digest: String?
        var after: String?
        var incoming: String?
        var sender: String?
        var sent: [String: String] = [:]
        var question: String?
        var outside: String?

        mutating func lastWords(_ words: String?) {
            guard let words = words?.trimmedNonEmpty else { return }
            let tail = words.split(whereSeparator: \.isNewline).last.map(String.init) ?? words
            if question == nil, let last = words.last, "?？".contains(last) {
                question = String(Told(words).text.suffix(480))
            } else if tail.range(of: #"(?i)^\s*(?:i(?:’|')m |i am |still |now )?waiting (?:on|for)\s+\S"#, options: .regularExpression) != nil {
                outside = Presence.kept(tail, 400)
            }
        }
    }

    struct Commission: Sendable {
        let agent: String
        let session: String?
        let attempt: String?
        let called: String?
        let reporting: [String: String]?
        let relay: String?
        let digest: String?
        let after: String?

        init(_ value: AgentJob) {
            agent = value.agent
            session = value.send?.session ?? value.codexThread ?? value.session
            attempt = value.attempt?.id
            called = value.attempt?.called
            reporting = value.attempt?.background?.reportingTurns
            after = value.attempt?.after
            if case .claude(_, let boundary)? = value.send {
                relay = value.transcriptRelay
                digest = boundary?.bodyDigest
            } else {
                relay = nil
                digest = value.attempt?.digest
            }
        }

        var sessionKey: String? { session ?? attempt }

        func holds(_ here: Presence) -> Bool {
            if agent == here.agent, let id = here.exchange.id, reporting?[here.session] == id { return true }
            guard agent == here.agent, sessionKey == here.session else { return false }
            let turn = here.exchange
            switch here.known {
            case .recorded(.codex):
                if let called { return called == turn.id }
                return attempt != nil && attempt == turn.client
            case .recorded(.claude):
                if let relay {
                    if let called, let client = turn.client { return called == client }
                    return relay == turn.relay && digest != nil && digest == turn.digest
                }
                guard let after, digest != nil, digest == turn.digest else { return false }
                return after == turn.after || (after == "start" && session == attempt && turn.after == nil)
            default: return false
            }
        }
    }

    var address: String { agent + ":" + session }
    var ask: String? { exchange.id.map { address + ":" + $0 } }

    func commissioned(_ jobs: [AgentJob]) -> Bool {
        jobs.contains { $0.agent == agent && Commission($0).holds(self) }
    }
}
