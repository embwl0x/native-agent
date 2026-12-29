import Synchronization
import Foundation
import SenseCore
import DeskCore
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
// Blueprint: | `TurnRunner+SpeakerEvidence.swift` | Read verified speakers, joined asks and exact quoted requests |

extension TurnRunner {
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

    public static func isUsersTurn(surface: String, sessionId: String, dataRoot: URL, turn: Turn) -> Bool {
        guard let envelope = turn.envelope, turn.origin == nil,
              envelope.agent == nil,
              let kind = SessionConversation.kind(sessionId, dataRoot: dataRoot),
              kind.isPersonConversation || kind == .builder && WorkConversation.handle(sessionId) != nil else { return false }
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

    final class TurnAsk: Sendable {
        let heard: String
        let continuing: Bool
        let answer: Experience.Obligation?
        private let runs: Mutex<Set<String>>
        init(heard: String, continuing: Bool, run: String, answer: Experience.Obligation?) {
            self.heard = heard; self.continuing = continuing; self.answer = answer; runs = Mutex([run])
        }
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

    static func requestHeard(_ quote: String, setting: String?, message: String, surface: String, session: String, dataRoot: URL,
                             turn: Turn) async -> RequestHeard {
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
            || (origin == nil && envelope.agent == nil && MyQueue.Door(rawValue: surface) != nil)) && turn.rows.draftRevision == nil && quotes(message)
        heard.found = heard.current
        guard let history = try? await SessionHistoryReader(dataRoot: dataRoot).messagesWithStats(forSessionId: session),
              history.stats.mode != "invalid_session_id",
              case .success(let lastChange) = Result(catching: { try setting.flatMap { try Self.lastChange(of: $0, in: history.messages) } })
        else { return heard }
        heard.readable = true
        let asks: [(row: HistoryChatMessage, author: String?, peer: String?)] = heard.found ? [] : history.messages.filter { $0.role == "user" }.map {
            ($0, ChatHistorySearchRow.persistedHistoryAuthor(role: $0.role, row: $0.heading), $0.row.line.speakers.first)
        }
        let historyPeers: [String] = asks.flatMap { item -> [String] in
            let persons = item.author == ChatHistorySearchRow.ownerAuthor
                || (item.peer == nil && envelope.verifiedUserId != nil && item.author == envelope.verifiedUserId)
            guard !persons, item.author != "human via bridge", let peer = item.peer else { return [] }
            return peer.split(separator: "\n").map(String.init)
        }
        let trust = PeerTrust.read(historyPeers, dataRoot: turn.dataRoot)
        for item in asks where !heard.found {
            let persons = item.author == ChatHistorySearchRow.ownerAuthor
                || (item.peer == nil && envelope.verifiedUserId != nil && item.author == envelope.verifiedUserId)
            if persons || item.author == "human via bridge"
                || item.peer.map({ $0.split(separator: "\n").allSatisfy { trust.ownerTrusts(String($0)) } }) == true {
                heard.found = item.row.directWords.map(quotes) == true
            }
        }
        heard.lastChange = lastChange
        return heard
    }

    private static func lastChange(of setting: String, in messages: [HistoryChatMessage]) throws -> [String: JSONValue]? {
        for row in messages.reversed() where row.facts["kind"] == .string(ChatTranscriptToolMessageKind.toolUse) {
            guard case .string(let result)? = try row.passing()?.objectValue?["metadata"]?.objectValue?["resultSummary"],
                  let receipt = try? JSONValue.parse(Data(result.utf8)),
                  ChatTranscriptEvidenceRendering.receiptField("setting", in: receipt) == .string(setting),
                  ChatTranscriptEvidenceRendering.receiptField("changed", in: receipt) == .bool(true) else { continue }
            return ["decided_by", "old_value", "new_value"].reduce(into: [:]) {
                $0[$1] = ChatTranscriptEvidenceRendering.receiptField($1, in: receipt)
            }
        }
        return nil
    }

    static func personsAsk(message: String, surface: String, session: String, dataRoot: URL, ask: TurnAsk, turn: Turn) async -> PersonsWords? {
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let door = surface.lowercased()
        let personTurn = isUsersTurn(surface: surface, sessionId: session, dataRoot: dataRoot, turn: turn)
            || (ask.continuing && turn.origin == nil && envelope.agent == nil
                && SessionConversation.kind(session, dataRoot: dataRoot)?.isPersonConversation == true
                && (door == "telegram" ? envelope.verifiedUserId.map { $0 == telegramOwnerId(dataRoot: dataRoot) } == true
                    : ["chat", "ios"].contains(door)))
        guard personTurn, CapabilityLifecycle.turnWriteCheck(turn)() == nil else { return nil }
        var said: [String] = ask.continuing || turn.rows.draftRevision != nil ? [] : [message], at: Date?
        let runs = await ask.allRuns(dataRoot: dataRoot)
        if let history = try? await SessionHistoryReader(dataRoot: dataRoot).messagesWithStats(forSessionId: session) {
            for row in history.messages where row.role == "user" {
                guard let run = row.savedRunID, runs.contains(run) else { continue }
                let author = ChatHistorySearchRow.persistedHistoryAuthor(role: row.role, row: row.heading), peer = row.row.line.speakers.first
                guard author == ChatHistorySearchRow.ownerAuthor || (peer == nil && envelope.verifiedUserId != nil && author == envelope.verifiedUserId)
                else { continue }
                if let words = row.directWords { said.append(words) }
                if let date = row.recordedDate { at = max(at ?? date, date) }
            }
        }
        let words = said.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return words.isEmpty ? nil : PersonsWords(words: words.joined(separator: "\n"), at: at ?? turn.startedAt)
    }

    static func telegramOwnerId(dataRoot: URL) -> String? {
        (try? TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false))?.ownerUserId.map(String.init)
    }
}
