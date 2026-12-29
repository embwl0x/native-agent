import Foundation
import NativeAgentShared
// Blueprint: | `AgentJob+Attempt.swift` | The one saved attempt of a job: its id, the digest of its exact words, what it comes after, what the other side calls it, the stop asked of it and by whom, sent and answered, the ending proved for it and a program of it that did not confirm it closed; read once from jobs saved before it existed |

extension AgentJob {
    struct Attempt: Codable, Sendable, Equatable {
        struct Ending: Codable, Sendable, Equatable {
            let outcome: JobOutcome
            let theirs: Bool
            let at: Date
        }

        enum Asker: String, Codable, Sendable { case agent, user }

        let id: String
        let digest: String?
        var after: String? = nil
        var sent: Date? = nil
        var arrivedAt: Date?
        var answeringAt: Date?
        var refusedAt: Date?
        var withdrawnAt: Date?
        var called: String? = nil
        var stop: Date? = nil
        var stopBy: Asker? = nil
        var stopSent: Date? = nil
        var stopAnswer: String? = nil
        var ending: Ending? = nil
        var unkept: Bool? = nil
        var unclosed: String? = nil
        var background: Background? = nil
        var sightTold: Bool? = nil
        var sight: Sight? = nil
        var ran: Ran? = nil
        var words: String? = nil
        var relay: RelayReturn? = nil
        var turn: String? = nil
        var usage: Usage? = nil
        var changed: SessionExchange.Changed? = nil

        init(words: String, id: String = UUID().uuidString.lowercased()) {
            self.id = id
            digest = SHA256Hex.of(utf8: words)
        }

        fileprivate init(id: String, sent: Date, called: String?, stop: Date?, ending: Ending?) {
            self.id = id
            digest = nil
            self.sent = sent; self.called = called; self.stop = stop; self.ending = ending
        }

        var interrupted: Bool { if case .interrupted? = ending?.outcome { true } else { false } }
    }

    struct Usage: Codable, Sendable, Equatable {
        let input: Int?
        let output: Int?
        let read: Int?
        let created: Int?
    }

    struct Earlier: Codable, Sendable, Equatable {
        let ending: String
        let standing: String
        let attempt: String?
        let commissionedBy: String?
        let turn: String?
        let startedAt: Date
        let endedAt: Date?
        let brief: String
        let report: Report?
        let check: Check?
    }

    enum Words: String, Codable, Sendable { case note, title, subject, detail }

    var ending: JobOutcome? { attempt?.ending?.outcome }

    var outcomeUnknown: Bool { state == .failed && endingUnknown }

    var stopAsker: String { attempt?.stopBy == .user ? "the user" : "you" }

    var stopStands: Bool {
        guard state.isTerminal, attempt?.stop != nil else { return false }
        return switch ending {
        case .stopped?, nil: true
        default: false
        }
    }

    public var stoppedByHer: Bool? {
        guard state.isTerminal else { return nil }
        if stopStands { return attempt?.stopBy == .user ? nil : true }
        return state == .stopped && !isOwn && restored != true ? false : nil
    }

    var codexTurn: String? {
        if case .codex? = send { return attempt?.called }
        return codexThread == nil ? nil : attempt?.called
    }

    mutating func sawCodexTurn(_ turn: String, thread: String?, at date: Date?) {
        if send == nil, codexThread == nil { codexThread = thread }
        if attempt?.called == nil { attempt?.called = turn }
        if let date { received(at: date, answering: true) }
    }

    func isTheirs(_ words: Words) -> Bool {
        switch words {
        case .note, .detail: theirs?.contains(words) == true
        case .title, .subject: request.map { !isOwn && ($0.theirs.map { $0.contains(words) } ?? true) } ?? false
        }
    }

    mutating func say(_ words: Words, _ text: String?, theirs marked: Bool = false) {
        switch words {
        case .note: note = text
        case .detail: detail = text
        case .title, .subject: return
        }
        let others = (theirs ?? []).filter { $0 != words }
        let now = marked && text != nil ? others + [words] : others
        theirs = now.isEmpty ? nil : now
    }

    struct Before: Decodable {
        struct Send: Decodable {
            struct Codex: Decodable { let clientID: String? }
            struct Claude: Decodable { let relay: String?, messageID: String? }
            let codex: Codex?
            let claude: Claude?
        }

        let stoppedByHer: Bool?
        let codexTurn: String?
        let send: Send?
    }

    func carrying(_ before: Before) -> AgentJob {
        guard attempt == nil else { return self }
        let lost = ["sight was lost", AgentJobs.uncertainStart, "The outcome is unknown", "how it ended is unknown"]
        let outcome: JobOutcome? = switch state {
        case .working, .needsYou: nil
        case .done, .delivered: .finished
        case .stopped: .stopped(detail ?? "")
        case .failed: lost.contains { detail?.contains($0) == true } ? nil : .failed(detail ?? "")
        }
        let ended = endedAt ?? updatedAt
        var job = self
        job.attempt = Attempt(id: before.send?.codex?.clientID ?? before.send?.claude?.relay ?? String(id.dropFirst(4)), sent: startedAt,
            called: before.codexTurn ?? before.send?.claude?.messageID, stop: before.stoppedByHer == true ? ended : nil,
            ending: outcome.map { .init(outcome: $0, theirs: false, at: ended) })
        return job
    }
}
