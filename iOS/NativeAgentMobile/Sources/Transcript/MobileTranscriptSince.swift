import Foundation
import NativeAgentShared

// Blueprint: | `MobileTranscriptSince.swift` | The first unread answer after the stretch the user finished. A saved bookmark is located by ID. Times place Today's activity between messages and describe the interval. |

struct TranscriptLastRead: Equatable, Sendable {
    let message: String
    let at: Date?

    init(message: String, at: Date?) {
        self.message = message
        self.at = at
    }

    init(note: String) {
        let parts = note.split(separator: "@", maxSplits: 1)
        message = parts.first.map(String.init) ?? note
        at = parts.count > 1 ? Double(parts[1]).map(Date.init(timeIntervalSince1970:)) : nil
    }

    var note: String { at.map { "\(message)@\($0.timeIntervalSince1970)" } ?? message }
}

struct TranscriptSince: Hashable, Sendable {
    let message: String
    let at: Date?
    var first: String?
    var visit: Date?
}

enum TranscriptStands: Equatable, Sendable {
    case nowhere
    case missing(TranscriptSince)
    case nothingCame(TranscriptSince)
    case line(TranscriptSince, id: String, host: String)
}

struct AgentDoing: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let at: Date
    let open: String?

    static func lines(_ today: PartFace?) -> [AgentDoing] {
        (today?.sections.first { $0.id == "did" }?.rows ?? []).flatMap { $0.rows ?? [$0] }.compactMap { row in
            guard let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row.at),
                  let title = row.title.trimmedNonEmpty else { return nil }
            return AgentDoing(id: row.id, title: title, at: at, open: row.open)
        }
        .sorted { $0.at < $1.at }
    }
}

enum MobileTranscriptSince {
    static func came(_ since: TranscriptSince?, rows: [MobileTranscriptRow], messages: [String: ChatMessage], doings: [AgentDoing],
                     live: String?) -> (blocks: [String: [TranscriptBlock]], stands: TranscriptStands) {
        guard let since else { return ([:], .nowhere) }
        let said = rows.filter { messages[$0.id] != nil && $0.id != live }
            .map { (id: $0.id, at: messages[$0.id]?.at ?? NativeTimestampFormat.parseISO8601FractionalFirst($0.createdAt)) }
        guard let stood = said.firstIndex(where: { $0.id == since.message }) else { return ([:], .missing(since)) }
        let read = since.at ?? said[stood].at, later = said[(stood + 1)...]
        let settled = live == nil ? Date.distantFuture : later.last?.at ?? read ?? .distantPast
        let did = (since.visit ?? read).map { visit in doings.filter { $0.at > visit && $0.at <= settled } } ?? []

        var out: [String: [TranscriptBlock]] = [:]
        var stands = TranscriptStands.nothingCame(since)
        if let first = since.first, let position = said.firstIndex(where: { $0.id == first }) {
            if position == 0 { stands = .line(since, id: first, host: first) }
            else {
                let host = said[position - 1].id
                let words = passed(from: read, to: said[position].at), id = "since-" + first
                out[host] = [TranscriptBlock(id: id, messageID: id, role: "system",
                                             kind: .reply(runs: [TranscriptRun(text: words)], ink: .quiet), source: words,
                                             lead: .message, foldGroup: nil)]
                stands = .line(since, id: id, host: host)
            }
        }
        for doing in did {
            let host = said.last { ($0.at ?? .distantFuture) <= doing.at }?.id ?? said[0].id
            out[host, default: []].append(block(doing))
        }
        return (out, stands)
    }

    private static func passed(from read: Date?, to first: Date?) -> String {
        guard let read, let first, first.timeIntervalSince(read) >= 60 else { return "First unread answer" }
        let gap = first.timeIntervalSince(read)
        let field: Date.ComponentsFormatStyle.Field = gap >= 86_400 ? .day : gap >= 3_600 ? .hour : .minute
        return (read..<first).formatted(.components(style: .wide, fields: [field])) + " later"
    }

    private static func block(_ doing: AgentDoing) -> TranscriptBlock {
        let id = "did-" + doing.id
        let time = doing.at.formatted(date: .omitted, time: .shortened) + "  "
        let link = doing.open.flatMap { try? TranscriptLink.open($0).url }
        return TranscriptBlock(id: id, messageID: id, role: "system",
                               kind: .reply(runs: [TranscriptRun(text: time), TranscriptRun(text: doing.title, link: link)], ink: .quiet),
                               source: time + doing.title, lead: .paragraph, foldGroup: nil)
    }
}
