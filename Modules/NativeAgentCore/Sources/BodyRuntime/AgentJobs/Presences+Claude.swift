import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Presences+Claude.swift` | Claude Code's live sessions, last close and outstanding saved asks from the newest exchange, reading again only what changed |

extension Presences {
    struct ClaudeLook: Sendable {
        private struct Ended: Sendable {
            let mark: SnapshotTailOpLog.FileStamp?
            let standing: SessionStory.Standing
            let tail: ClaudeSessions.Sources.Tail
            let writtenAt: Date?
        }

        private(set) var local = ClaudeSessions.Local()
        private(set) var presences: [Presence] = []
        private var endings: [String: Ended] = [:]
        private var gone: Presence?
        private(set) var saved: [Presence] = []
        private(set) var savedUnread = false

        static func folders(_ home: URL) -> [URL] {
            [home.appendingPathComponent(".claude/sessions", isDirectory: true), ClaudeSessions.Sources.indexFolder(home)]
        }

        @concurrent func looked(for contact: AgentPeerContact, root: URL, now: Date) async throws -> ClaudeLook {
            var next = ClaudeLook()
            next.gone = gone
            let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: root, turn: Turn(root: root))
            next.local = try await sources.reading(local)
            next.local.transcripts = [:]
            lazy var folders = Result { try sources.projects() }
            func newest(_ id: String, _ standing: SessionStory.Standing, into look: inout ClaudeLook) -> ClaudeSessions.Sources.Tail? {
                let known = local.transcripts[id]
                let stamp = known.flatMap { SnapshotTailOpLog.fileStamp($0) }
                let path: URL?
                if let known, stamp != .absent { path = known }
                else { path = try? sources.transcript(id, in: folders.get()) }
                guard let path else { return nil }
                look.local.transcripts[id] = path
                let mark = path == known ? stamp : SnapshotTailOpLog.fileStamp(path)
                let ended = ending(of: id, standing: standing, sources: sources, path: path, mark: mark)
                look.endings[id] = ended
                return ended?.tail
            }
            let catalog = next.local.catalog.sessions
            for (id, live) in next.local.live {
                let standing = ClaudeSessions.Sources.standing(live.status)
                let tail = newest(id, standing, into: &next)
                next.presences.append(Self.presence(live, contact: contact, saved: catalog[id], standing: standing, ended: tail))
            }
            let here = Set(next.presences.map(\.session))
            let closed = presences.filter { $0.isOpen && !here.contains($0.session) }.max { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
            if let closed {
                next.gone = Presence(peer: contact.id, name: contact.name, session: closed.session, title: closed.title, folder: closed.folder,
                                     standing: .closed, since: now, stopped: closed.standing == .working ? now : closed.stopped, known: .recorded(.claude))
            }
            if let id = next.gone?.session, here.contains(id) || catalog[id]?.archived == true { next.gone = nil }
            if next.presences.isEmpty, next.gone == nil, next.local.unreadRecords == 0,
               let last = catalog.values.filter({ !$0.archived }).max(by: { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }) {
                let at = Self.date(last.updatedAt)
                next.gone = Presence(peer: contact.id, name: contact.name, session: last.id, title: Presence.kept(last.title, 480), folder: last.cwd,
                                     standing: .closed, since: at, stopped: at, known: .recorded(.claude))
            }
            next.local.presences = Dictionary(next.presences.map { ($0.session, $0) }, uniquingKeysWith: { first, _ in first })
            if var gone = next.gone {
                gone.question = Presence.kept(catalog[gone.session]?.needsAction)
                if let tail = newest(gone.session, .closed, into: &next) { gone.take(tail) }
                next.presences.append(gone)
            }
            let tracked = Set(presences.map(\.session) + saved.map(\.session))
            for session in catalog.values where !session.archived && !here.contains(session.id) && next.gone?.session != session.id {
                try Task.checkCancellation()
                let tail = newest(session.id, .closed, into: &next)
                if tail == nil, next.local.transcripts[session.id] != nil || (try? folders.get()) == nil { next.savedUnread = true }
                let question = Presence.kept(session.needsAction)
                guard question != nil || tail?.exchange.question != nil || tail?.exchange.outside != nil ||
                      tail?.exchange.incoming != nil || tail?.exchange.sent.isEmpty == false || tracked.contains(session.id) else { continue }
                let at = Self.date(session.updatedAt)
                var last = Presence(peer: contact.id, name: contact.name, session: session.id, title: Presence.kept(session.title),
                                    folder: session.cwd, standing: .closed, since: at, stopped: at, question: question, known: .recorded(.claude))
                if let tail { last.take(tail) }
                next.saved.append(last)
            }
            return next
        }

        func writing(after since: Date) -> [Presence] {
            guard let contact = presences.first else { return [] }
            return endings.compactMap { id, entry in
                let tail = entry.tail
                guard let at = entry.writtenAt, at > since,
                      tail.exchange.by == nil, tail.exchange.sender == nil, tail.exchange.relay == nil else { return nil }
                var here = Presence(peer: contact.peer, name: contact.name, session: id,
                                    folder: local.live[id]?.cwd ?? local.catalog.sessions[id]?.cwd ?? tail.cwd,
                                    standing: entry.standing, known: .recorded(.claude), exchange: tail.exchange)
                here.exchange.writtenAt = at
                return here
            }
        }

        static func date(_ milliseconds: Int64?) -> Date? {
            milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
        }

        private func ending(of id: String, standing: SessionStory.Standing, sources: ClaudeSessions.Sources,
                            path transcript: URL, mark: SnapshotTailOpLog.FileStamp?) -> Ended? {
            if let mark, let known = endings[id], known.standing == standing, known.mark == mark { return known }
            do {
                let file = try sources.open(transcript)
                defer { try? file.close() }
                let heard = endings[id]?.tail.asked
                var tail = try sources.tail(file, size: file.seekToEnd(), saved: nil, briefs: sources.briefs(id, in: []),
                                            standing: standing, newestOnly: standing != .working || heard != nil)
                if tail.asked == nil { tail.asked = heard }
                return Ended(mark: mark, standing: standing, tail: tail, writtenAt: NativeTimestampFormat.parseOptionalISO8601FractionalFirst(tail.askedAt))
            } catch { return nil }
        }

        func holds(_ id: String, at path: URL) -> Bool {
            guard let mark = endings[id]?.mark else { return false }
            return mark == SnapshotTailOpLog.fileStamp(path)
        }

        private static func presence(_ live: ClaudeSessions.Live, contact: AgentPeerContact, saved: ClaudeSessions.Sources.Saved?,
                                     standing: SessionStory.Standing, ended: ClaudeSessions.Sources.Tail?) -> Presence {
            var here = Presence(peer: contact.id, name: contact.name, session: live.id, title: Presence.kept(saved?.title ?? live.name, 480), folder: live.cwd,
                                standing: standing, since: date(live.since), known: .recorded(.claude), process: live.process, socket: live.socket)
            if standing != .working, standing != .unknown { here.stopped = here.since }
            if let ended, standing != .working || ended.ended == .going || ended.ended == .waiting {
                here.take(ended)
            }
            switch standing {
            case .waiting: here.question = Presence.kept(ended?.exchange.question ?? live.waitingFor)
            case .idle:
                if ended?.ended == .failed {
                    here.standing = ended?.why == "rate_limit" ? .resting : .failed
                } else if let needed = Presence.kept(saved?.needsAction) {
                    here.standing = .waiting
                    here.question = needed
                    here.closingQuestion = true
                }
            default: break
            }
            return here
        }
    }
}

extension Presence {
    mutating func take(_ tail: ClaudeSessions.Sources.Tail) {
        exchange = tail.exchange
        ended = tail.ended
        closing = tail.closing
        why = tail.why
        title = title ?? Presence.kept(tail.title, 480)
        request = tail.request
        asked = tail.asked
        progress = tail.latest
        moved = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(tail.at)
        if standing != .working, let end = exchange.endedAt { stopped = end }
    }
}
