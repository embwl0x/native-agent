import Synchronization
import Foundation
import SenseCore
import DeskCore
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
// Blueprint: | `SwiftNativeChatOrchestrationClient+SpeakerEvidence.swift` | Read verified speakers, joined asks and exact quoted requests |

extension SwiftNativeChatOrchestrationClient {
    static func cognitivePeerSpeaker(sessionId: String, dataRoot: URL, turn: Turn) -> String? {
        var metadata: [String: JSONValue] = ["sessionId": .string(sessionId)]
        if let origin = turn.origin {
            var object: [String: JSONValue] = [:]
            if let agent = origin.agent { object["agent"] = .string(agent) }
            if let authored = origin.authored { object["authored"] = .string(authored.rawValue) }
            metadata["origin"] = .object(object)
        }
        return CognitiveSubstrate.peerIdentity(metadata: metadata, dataRoot: dataRoot).map(CognitiveCareProvenance.personKey)
    }

    /// Direct-conversation ingress proof shared by user-turn stamps and pinned conversation requests; the caller checks its current request context.
    /// Wakes, peers, bridges and other senders cannot claim the user's return.
    public static func isUsersTurn(surface: String, sessionId: String, dataRoot: URL, turn: Turn) -> Bool {
        guard let envelope = turn.envelope, turn.origin == nil,
              envelope.agent == nil,
              SessionConversation.kind(sessionId, dataRoot: dataRoot)?.isPersonConversation == true else { return false }
        switch surface.lowercased() {
        case "chat":
            return envelope.declaredRemote == false
        case "ios":
            return envelope.commandSignatureVerified == true
        case "telegram":
            guard let sender = envelope.verifiedUserId,
                  let owner = telegramOwnerId(dataRoot: dataRoot) else { return false }
            return sender.trimmingCharacters(in: .whitespacesAndNewlines) == owner
        default:
            return false
        }
    }

    /// The ask a turn is acting on now: the heard experience it answers (its own for a fresh turn; for a continuation after a card, the
    /// earlier turn's, named by the envelope's `answerExperienceID`), whose `run` evidence names every run that worked on that ask, and the
    /// runs of messages that joined the turn while it ran (`ChatTurnSteering` arrivals this turn read). The user's messages of this ask
    /// are their rows with one of those runs.
    final class TurnAsk: Sendable {
        let heard: String
        /// True when this turn carries on an earlier turn's ask (a card's continuation), whose message is not this turn's own.
        let continuing: Bool
        private let runs: Mutex<Set<String>>
        init(heard: String, continuing: Bool, run: String) { self.heard = heard; self.continuing = continuing; runs = Mutex([run]) }
        func joined(_ run: String) { runs.withLock { _ = $0.insert(run) } }
        func allRuns(dataRoot: URL) async -> Set<String> {
            let own = runs.withLock { $0 }
            let recorded = (try? await ExperienceStore.at(dataRoot).experience(heard))?.evidence.filter { $0.source == "run" }.map(\.id) ?? []
            return own.union(recorded)
        }
    }

    struct RequestHeard: Sendable {
        var current = false
        var found = false
        var readable = false
        var lastChange: [String: JSONValue]?
    }

    /// Request evidence for the agent's own dials below Full Mac on a turn that is not the user's own ask (`Turn.settingRequestEvidence`):
    /// were the quote's words said in this conversation by someone whose words count (the user, a trusted agent, a human relayed through a
    /// bridge). A message says a quote when it contains the quote whole, or one of the quote's quoted runs of three words or more (a transport
    /// may wrap the request with attribution). A tool result, a page, a file, a helper and the agent's own words are no message here.
    static func requestHeard(_ quote: String, setting: String?, message: String, surface: String, session: String, dataRoot: URL,
                             turn: Turn) async -> RequestHeard {
        // Match quoted request text even when a transport wraps it with attribution.
        let marks = CharacterSet(charactersIn: "\"“”'‘’")
        let segments = quote.components(separatedBy: marks)
            .map { TextNormalization.lowercasedWithCollapsedWhitespace($0)
                .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) }
            .filter { $0.split(separator: " ").count >= 3 }
        let candidates = [TextNormalization.lowercasedWithCollapsedWhitespace(quote)] + segments
        func quotes(_ text: String) -> Bool {
            let normalized = TextNormalization.lowercasedWithCollapsedWhitespace(text)
            return candidates.contains { normalized.contains($0) }
        }
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let origin = turn.origin
        let lane = (origin?.agent ?? envelope.agent) == "agent"
            ? PeerDataTaint.attestedPeerID(turn: turn).map { "peer:" + $0 } : origin?.agent ?? envelope.agent
        var heard = RequestHeard()
        heard.current = (origin?.authored == .human || lane.map({ PeerDataTaint.ownerTrusts(turn.dataRoot, $0) }) == true
            || (origin == nil && envelope.agent == nil && MyQueue.Door(rawValue: surface) != nil)) && quotes(message)
        heard.found = heard.current
        guard let history = try? await SessionHistoryReader(dataRoot: dataRoot).messagesWithStats(
            forSessionId: session, strictEvidence: true),
            !["read_failed", "invalid_encoding", "invalid_session_id"].contains(history.stats.mode),
            history.stats.malformedRowCount == 0, history.stats.invalidShapeRowCount == 0 else { return heard }
        heard.readable = true
        let rows: [(row: HistoryChatMessage, fields: [String: JSONValue], author: String?, peer: String?)] = history.messages.compactMap { row in
            guard case .object(let fields)? = row.extras else { return nil }
            let author = SwiftToolDispatcher.persistedHistoryAuthor(role: row.role, row: fields)
            let peer = row.role == "user" ? SwiftToolDispatcher.persistedHistoryPeer(role: row.role, row: fields) : nil
            return (row, fields, author, peer)
        }
        let historyPeers: [String] = heard.found ? [] : rows.flatMap { item -> [String] in
            let persons = item.author == SwiftToolDispatcher.ownerAuthor
                || (item.peer == nil && envelope.verifiedUserId != nil && item.author == envelope.verifiedUserId)
            guard !persons, item.author != "human via bridge", let peer = item.peer else { return [] }
            return peer.split(separator: "\n").map(String.init)
        }
        let trust = PeerTrust.read(historyPeers, dataRoot: turn.dataRoot)
        for item in rows {
            if !heard.found {
                let persons = item.author == SwiftToolDispatcher.ownerAuthor
                    || (item.peer == nil && envelope.verifiedUserId != nil && item.author == envelope.verifiedUserId)
                if persons || item.author == "human via bridge"
                    || item.peer.map({ $0.split(separator: "\n").allSatisfy { trust.ownerTrusts(String($0)) } }) == true {
                    heard.found = quotes(item.row.content)
                }
            }
            guard let setting, case .object(let metadata)? = item.fields["metadata"],
                  metadata["kind"] == .string(ChatTranscriptToolMessageKind.toolUse),
                  case .string(let result)? = metadata["resultSummary"],
                  let receipt = try? JSONValue.parse(Data(result.utf8)),
                  ChatTranscriptEvidenceRendering.receiptField("setting", in: receipt) == .string(setting),
                  ChatTranscriptEvidenceRendering.receiptField("changed", in: receipt) == .bool(true) else { continue }
            heard.lastChange = ["decided_by", "old_value", "new_value"].reduce(into: [:]) {
                $0[$1] = ChatTranscriptEvidenceRendering.receiptField($1, in: receipt)
            }
        }
        return heard
    }

    /// The user's own ask this turn acts on (`Turn.personsAsk`), from Mac chat, their signed phone, Telegram when the verified sender matches
    /// the sole configured user (`isUsersTurn`), or a card continuing such an ask. No untrusted agent may steer it. The ask is the user's own
    /// messages of it (`TurnAsk`): this turn's (never a continuation's, which is the card's outcome), those that joined it while it ran, and
    /// the one a card's answer continues. Nil on any other turn, so its levers keep their card.
    static func personsAsk(message: String, surface: String, session: String, dataRoot: URL, ask: TurnAsk, turn: Turn) async -> String? {
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let door = surface.lowercased()
        let personTurn = isUsersTurn(surface: surface, sessionId: session, dataRoot: dataRoot, turn: turn)
            || (ask.continuing && turn.origin == nil && envelope.agent == nil
                && SessionConversation.kind(session, dataRoot: dataRoot)?.isPersonConversation == true
                && (door == "telegram" ? envelope.verifiedUserId.map { $0 == telegramOwnerId(dataRoot: dataRoot) } == true
                    : ["chat", "ios"].contains(door)))
        guard personTurn, CapabilityLifecycle.turnWriteCheck(turn)() == nil else { return nil }
        var said: [String] = ask.continuing ? [] : [message]
        let runs = await ask.allRuns(dataRoot: dataRoot)
        if let history = try? await SessionHistoryReader(dataRoot: dataRoot).messagesWithStats(forSessionId: session, strictEvidence: true) {
            for row in history.messages where row.role == "user" {
                guard case .object(let fields)? = row.extras, let run = fields["runId"]?.stringValue, runs.contains(run) else { continue }
                let author = SwiftToolDispatcher.persistedHistoryAuthor(role: row.role, row: fields)
                let peer = SwiftToolDispatcher.persistedHistoryPeer(role: row.role, row: fields)
                guard author == SwiftToolDispatcher.ownerAuthor || (peer == nil && envelope.verifiedUserId != nil && author == envelope.verifiedUserId)
                else { continue }
                said.append(row.content)
            }
        }
        let words = said.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return words.isEmpty ? nil : words.joined(separator: "\n")
    }

    /// Return the bot's configured user ID only when the allowlist resolves to a single user. The caller checks the verified sender against it.
    static func telegramOwnerId(dataRoot: URL) -> String? {
        let path = dataRoot.appendingPathComponent("telegram/config.json")
        guard let data = try? Data(contentsOf: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let users = Set(["allowed_user_ids", "allowedUserIds"].flatMap { key in
            ((object[key] as? [Any]) ?? []).map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }
        }.filter { !$0.isEmpty })
        // A sole private chat is its user's id, as TelegramBotConfig.ownerUserId defines.
        let ids = users.isEmpty ? Set(["allowed_chat_ids", "allowedChatIds"].flatMap { key in
            ((object[key] as? [Any]) ?? []).compactMap { Int64("\($0)") }.filter { $0 > 0 }.map(String.init)
        }) : users
        return ids.count == 1 ? ids.first : nil
    }
}
