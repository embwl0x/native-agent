import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
import SenseCore
// Blueprint: | `BodyFaceTranscripts+Notice.swift` | The one notice of a shown conversation: its revision, which moves when an answer about it would differ, the row being written with its newest words as it leaves, and what it says and waits on; made while it is watched for what its rows stand among, and the newest value replaces one not yet sent |

extension BodyFaceTranscripts {
    @MainActor @Observable final class Reading {
        let latest = LatestRead()
        @ObservationIgnored private(set) var since: [SinceAnswer] = []
        var known: (reading: ConversationReading, reach: ConversationAsk?, count: UInt64)?

        func follow(_ changes: AsyncStream<Void>, in session: String, engine: NativeAgentEngine, signal: AsyncStream<Void>.Continuation) async {
            for await ready in Observations({ self.known != nil }) where ready { break }
            for await _ in changes {
                let now = await engine.sinceAnswers(in: session)
                guard !Task.isCancelled else { return }
                if now != since {
                    since = now
                    signal.yield()
                }
            }
        }
    }

    private struct Sight: Equatable, Sendable {
        let contact: String?
        let version: UInt64
        let status: TranscriptReadout.ReadStatus
        let writing: String?
        let speaks: Bool
        let busy: Bool
    }

    func watch(_ session: String) async {
        let contact = Self.contact(session)
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let inbox = NotificationCenter.default.observeSynchronously(for: PageFacePublished.self) { message in
            if message.page == "inbox" { signal.yield() }
        }
        let root = engine.dataRoot.standardizedFileURL.path
        let sends = NotificationCenter.default.observeSynchronously(for: AgentMessageStanding.Moved.self) { message in
            if message.session == session { signal.yield() }
        }
        let settled = NotificationCenter.default.observeSynchronously(for: ViewSettled.self) { message in
            if message.root == root, contact != nil || message.session == session { signal.yield() }
        }
        defer {
            NotificationCenter.default.removeObserver(inbox)
            NotificationCenter.default.removeObserver(sends)
            NotificationCenter.default.removeObserver(settled)
            signal.finish()
        }
        let looker = UUID()
        await engine.pages.shows(by: looker) { [weak self] page in
            guard page == "inbox" else { return false }
            return await self?.showsCards(in: session) == true
        }
        if let contact { engine.contactThreads.look(at: contact, by: looker) }
        await withTaskGroup(of: Void.self) { group in
            if let contact {
                let thread = Observations { self.see(thread: contact) }
                group.addTask { for await _ in thread { signal.yield() } }
            } else {
                let transcripts = engine.transcripts, sights = Observations { self.sight(of: session) }
                group.addTask {
                    var last: Sight?
                    for await now in sights {
                        if now == last { await self.wrote(session) } else {
                            last = now
                            signal.yield()
                        }
                    }
                }
                let (sources, moved) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                group.addTask {
                    await transcripts.watchChanges(sessionID: session) {
                        do {
                            _ = try await transcripts.refreshDisplayedMessages(sessionId: session, reaching: self.reaching(self.asked[session]))
                            moved.yield()
                            if self.asked[session]?.reachesAway == true || self.followsAsk(in: session, from: session) { signal.yield() }
                        } catch { await self.publish(session) }
                    }
                }
                group.addTask {
                    for await change in NotificationCenter.default.messages(for: ChatTranscriptDidChange.self) {
                        if change.sessionID != session, await self.followsAsk(in: session, from: change.sessionID) { signal.yield() }
                    }
                }
                let owner = engine, read = readingForWatch(session)
                let links = Observations { read.known?.reading.links.changed(in: owner.out.out) == true }
                group.addTask {
                    for await changed in links where changed { signal.yield() }
                }
                group.addTask {
                    for await _ in await owner.sessionsMoved() { moved.yield() }
                }
                group.addTask { await read.follow(sources, in: session, engine: owner, signal: signal) }
            }
            for await _ in changes {
                guard !Task.isCancelled else { break }
                await publish(session)
            }
            group.cancelAll()
        }
        engine.contactThreads.lookAway(looker)
        await engine.pages.shows(by: looker, nil)
    }

    private func followsAsk(in session: String, from source: String) -> Bool {
        reads[session]?.known?.reading.standing.beside.values.contains { $0.answers?.session == source } == true
    }

    private func sight(of session: String) -> Sight {
        let writing = engine.turns.streamingBubbleID(for: session)
        let words = writing.flatMap { engine.transcripts.streamingTailBox(forMessage: $0).content }
        return Sight(contact: contactName(session), version: engine.transcripts.structureVersion(for: session),
                     status: engine.transcripts.transcriptReadStatus(for: session), writing: writing,
                     speaks: words?.contains { !$0.isWhitespace } == true, busy: engine.turns.busySessions.contains(session))
    }

    private func see(thread contact: String) {
        let owner = engine.contactThreads
        _ = owner.lines[contact]
        _ = owner.partial(for: contact)
        _ = owner.flight(for: contact)
        _ = owner.contacts
        _ = owner.helpers
        _ = owner.loaded
        _ = owner.helpersLoaded
        _ = owner.contactRefreshError
        _ = owner.issue(for: contact)
        _ = owner.helpersRefreshError
        _ = engine.persona.displayName
        _ = engine.transcripts.sessions
        _ = engine.transcripts.sessionIndexError
        _ = engine.transcripts.hasLoadedSessionIndex
    }

    private func showsCards(in session: String) -> Bool {
        Self.asks(engine.transcripts.displayedTranscript(for: session).messages)
    }

    private func contactName(_ session: String) -> String? {
        engine.transcripts.sessions.first { $0.id == session }.flatMap { ChatShellConversationRow.contact(for: $0, doors: engine.contacts.doors) }?.name
    }

    func publish(_ session: String) async {
        do {
            if Self.contact(session) == nil {
                switch engine.transcripts.transcriptReadStatus(for: session) {
                case .current: break
                case .loading: return
                case .unavailable(let cause): throw BodyFaceServices.failure("transcript_read_failed", cause)
                }
                let held = engine.transcripts.displayedTranscript(for: session)
                if !held.isComplete, let ask = asked[session],
                   held.messages.first.map({ TranscriptGrouping.inRun($0) }) == true ||
                   ask.tail.map({ tail in !held.messages.contains { $0.id == tail.from } }) == true {
                    try await reach(ask)
                }
            }
            _ = try await take(session)
        } catch is CancellationError {
        } catch {
            let failure = WireFailure(code: "conversation_read_failed", message: "The conversation could not be read.",
                                      cause: NativeAppSecretRedactor.redactText(error.localizedDescription), effects: .none)
            readingForWatch(session).latest.write { enqueue(ConversationFace(session: session, state: .unavailable(failure), contactName: contactName(session))) }
        }
    }

    func take(_ session: String) async throws -> (reading: ConversationReading, revision: ConversationRevision) {
        let reach = asked[session]
        let watch = readingForWatch(session)
        let taken = try await watch.latest.read({
            let reading = try await self.reading(session)
            return (reading: reading, writing: try await reading.writingRow())
        }, publish: { taken in
            let reading = taken.reading
            if watch.known?.reading.standing != reading.standing || watch.known?.reading.gapIsAbove != reading.gapIsAbove {
                count += 1
                watch.known = (reading, reach, count)
            } else if let number = watch.known?.count {
                watch.known = (reading, reach, number)
            }
            enqueue(ConversationFace(session: session, state: reading.state, revision: revision(of: reading), writing: taken.writing,
                said: reading.said, waitingForPerson: reading.waits, trouble: reading.trouble, contactName: contactName(session)))
        })
        return (taken.reading, revision(of: taken.reading))
    }

    private func revision(of reading: ConversationReading) -> ConversationRevision {
        let now = reads[reading.session]?.known.map {
            $0.reading.standing == reading.standing && $0.reading.gapIsAbove == reading.gapIsAbove ? $0.count : $0.count - 1
        }
        return ConversationRevision(life: life, count: now ?? 0)
    }

    private func readingForWatch(_ session: String) -> Reading {
        if let read = reads[session] { return read }
        let read = Reading()
        reads[session] = read
        return read
    }

    private func wrote(_ session: String) {
        if let face = faces[session], face.writing != nil { enqueue(face) }
    }

    private func enqueue(_ face: ConversationFace) {
        guard shows(face.session) else { return }
        faces[face.session] = face
        pending.insert(face.session)
        guard delivery == nil else { return }
        delivery = Task {
            defer { delivery = nil }
            while let session = pending.popFirst() {
                guard var face = faces[session] else { continue }
                if let words = face.writing.flatMap({ engine.transcripts.streamingTailBox(forMessage: $0.id).content }) {
                    face.writing?.record.content = words
                }
                await engine.face.post(face, at: .conversation(session: session))
            }
        }
    }
}
