import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `HeardPromises.swift` | The opening and joined words held through their reader's settlement and judgment, the promises filed from its conversation meanwhile, and per-message subject decisions for catch-up after both |

final class HeardPromises: TurnPart, Sendable {
    static let unset: HeardPromises? = nil

    private struct Key: Hashable {
        let root: URL
        let id: String
    }

    private struct State {
        var rows: [String] = []
        var opening: Experience?
        var shown: Set<String> = []
        var handles: Set<String> = []
        var subjects: [String: Set<String>] = [:]
        var considered: [String: Set<String>] = [:]
        var judgments = 0
        var ended = false
        var releases: [String: (row: String, release: @Sendable () async -> Void)] = [:]
    }

    private static let readers = Mutex<[Key: HeardPromises]>([:])
    private let state = Mutex(State())
    private let root: URL
    private let session: String
    private let began = Date()

    init(_ root: URL, session: String) { (self.root, self.session) = (root.standardizedFileURL, session) }

    func enter(_ turn: Turn) {
        let keys = (["turn:" + turn.id] + turn.causes.filter { $0.hasPrefix("happening:") }).map { Key(root: root, id: $0) }
        Self.readers.withLock { readers in
            for key in keys where readers[key] == nil {
                readers[key] = self
                state.withLock { $0.rows.append(key.id) }
            }
        }
    }

    func take(_ row: Experience, opening: Bool) {
        let key = Key(root: root, id: row.id)
        Self.readers.withLock { readers in
            readers[key] = self
            state.withLock {
                $0.rows.append(row.id)
                if opening { $0.opening = row }
            }
        }
    }

    var handles: [String]? { state.withLock { $0.handles.isEmpty ? nil : $0.handles.sorted() } }

    var opening: Experience? { state.withLock { $0.opening } }

    var held: Set<String> { state.withLock { Set($0.releases.keys) } }

    static func hold(_ declaration: String, for id: String, in root: URL, subject: Bool, release: @escaping @Sendable () async -> Void) -> Bool {
        let key = Key(root: root.standardizedFileURL, id: id)
        return readers.withLock { readers in
            guard let reader = readers[key] else { return false }
            reader.state.withLock { state in
                if subject { state.subjects[declaration, default: []].insert(id) }
                if let held = state.releases[declaration],
                   let first = state.rows.first(where: { $0 == held.row || $0 == id }), first == held.row { return }
                state.releases[declaration] = (id, release)
            }
            return true
        }
    }

    static func hold(_ item: DeskItem, in root: URL, release: @escaping @Sendable () async -> Void) -> Bool {
        let root = root.standardizedFileURL
        guard let step = item.step, !step.promiseCaptures.isEmpty, step.action == nil, step.say == nil else { return false }
        let filed = item.nextMove.when == .ownTurn ? step.filedAt.flatMap(DeskClock.parseISO) : nil
        let session = step.heardIn?.session ?? step.session
        let news = MyQueue.entry(item).flatMap { MyQueue.releaseNotes(for: $0).last?.text }
        guard filed != nil && session != nil || news != nil else { return false }
        return readers.withLock { readers in
            guard let (key, reader) = readers.first(where: { key, reader in
                guard key.root == root else { return false }
                if let news { return news.hasSuffix(MyQueue.releaseRecord(key.id)) }
                return reader.session == session && filed.map { reader.began < $0 } == true
            }) else { return false }
            reader.state.withLock { $0.releases["opening:" + item.handle] = (key.id, release) }
            return true
        }
    }

    static func hold(_ entry: MyQueue.Entry, note: String, in root: URL, release: @escaping @Sendable () async -> Void) -> Bool {
        let root = root.standardizedFileURL, step = entry.step
        guard let wait = step.causalWait, !step.promiseCaptures.isEmpty, step.action == nil, step.say == nil else { return false }
        return readers.withLock { readers in
            guard let (key, reader) = readers.first(where: { $0.key.root == root && note.hasSuffix(MyQueue.releaseRecord($0.key.id)) }) else { return false }
            reader.state.withLock { $0.releases[MyQueue.causalPrefix(entry.item.handle, wait)] = (key.id, release) }
            return true
        }
    }

    static func holds(_ declaration: String, in root: URL) -> Bool {
        let root = root.standardizedFileURL
        return readers.withLock { readers in
            readers.contains { $0.key.root == root && $0.value.state.withLock { $0.releases[declaration] != nil } }
        }
    }

    func judging() { state.withLock { $0.judgments += 1 } }

    func finish(judgment: Bool) async {
        let releases = Self.readers.withLock { readers in
            state.withLock { state -> [@Sendable () async -> Void] in
                if judgment { state.judgments -= 1 } else { state.ended = true }
                guard state.ended, state.judgments == 0 else { return [] }
                for id in state.rows {
                    let key = Key(root: root, id: id)
                    if readers[key] === self { readers[key] = nil }
                }
                defer { state.releases.removeAll() }
                return state.releases.compactMap { declaration, held in
                    if let rows = state.subjects[declaration] {
                        let missed = rows.subtracting(state.considered[declaration] ?? [])
                        if missed.isEmpty { return nil }
                        for (key, other) in readers where key.root == root && other !== self {
                            let passed = other.state.withLock { next in
                                guard next.subjects[declaration] != nil else { return false }
                                next.subjects[declaration]?.formUnion(missed)
                                return true
                            }
                            if passed { return nil }
                        }
                    }
                    return held.release
                }
            }
        }
        for release in releases { await release() }
    }

    func present(_ entries: [MyQueue.Entry], brought: [String: String], opening: Bool) -> String {
        var lines: [String] = []
        for entry in entries {
            guard let wait = entry.step.causalWait, let came = brought[entry.item.handle] else { continue }
            let key = MyQueue.causalPrefix(entry.item.handle, wait)
            let first = Self.readers.withLock { readers -> Bool? in
                if readers.contains(where: { $0.key.root == root && $0.value !== self && $0.value.state.withLock { $0.shown.contains(key) } }) { return nil }
                return state.withLock { state in
                    state.handles.insert(entry.item.handle)
                    return state.shown.insert(key).inserted
                }
            }
            guard let first, first || opening else { continue }
            let words = NativeContextProjectionText.clean(entry.step.words.trimmedNonEmpty ?? entry.item.plainTitle)
            var line = entry.name + " · " + words + " · came: " + NativeContextProjectionText.clean(came)
            if let action = entry.step.actionText { line += " · " + action }
            lines.append(line)
        }
        return lines.isEmpty ? "" : "My open promises that this message brings (one I leave open comes back)\n" + lines.joined(separator: "\n")
    }
}

extension Turn {
    var metWaits: Set<String> {
        (self[HeardPromises.self]?.held ?? []).union([self[WorkConversation.Wake.self]?.met].compactMap(\.self))
    }
}

extension HeardPromises {
    enum Decision: String, Codable, Sendable { case reader, quiet, release }

    static func decisions(for id: String, in root: URL) async throws -> [String: Decision] {
        let rows = try await ExperienceStore.at(root).details(.init(sources: [Attention.detailSource], subjects: [id], kinds: [Attention.promiseKind]))
        var saved: [String: Decision] = [:]
        for row in rows {
            guard let kept = try? JSONDecoder().decode([String: String].self, from: row.row) else {
                nativeLog("A saved decision about the waits %@ meets could not be read; they are weighed again.", id)
                continue
            }
            saved.merge(kept.compactMapValues(Decision.init(rawValue:))) { first, _ in first }
        }
        return saved
    }

    static func weigh(_ topics: [MyQueue.Entry], words: String, id: String, in root: URL,
                      flow: (any ContextTurnPreparing)?, selected: Decision) async throws -> [String: Decision] {
        let chosen = try await ResidentWorkContext.chosen(topics, hearing: words, by: flow, dataRoot: root)
        var decisions: [String: Decision] = [:]
        for entry in topics {
            guard let wait = entry.step.causalWait, let picked = chosen[entry.item.handle] else { continue }
            decisions[MyQueue.causalPrefix(entry.item.handle, wait)] = picked ? selected : .quiet
        }
        if !decisions.isEmpty {
            try await Attention.note(Attention.promiseKind, subject: id, row: JSONEncoder().encode(decisions), dataRoot: root)
        }
        return decisions
    }

    static func authorized(_ step: DeskStep, for row: Experience, in root: URL) -> Bool {
        guard step.trusted(in: root), (row.steeredBy ?? []).allSatisfy({ PeerDataTaint.ownerTrusts(root, $0) }) else { return false }
        guard let author = row.attribution, author.isCorrespondent,
              author.speaker == .owner || PeerDataTaint.ownerTrusts(root, author.speakerKey) else { return false }
        let required = step.fileAccessCeiling ?? .init()
        guard let access = row.heardAccess, access.invalidMode == nil, required.invalidMode == nil else { return false }
        if required.modes.isEmpty { return !access.readOnly && !access.workspace && !access.noPathfulReads }
        return access.holds(required) && required.holds(access)
    }

    static func matches(_ row: Experience, in state: DeskState, root: URL, authorizedOnly: Bool,
                        excluding known: [String: Decision] = [:]) async
        -> (exact: [MyQueue.Entry], topics: [MyQueue.Entry], brought: [String: String]) {
        let now = Date()
        lazy var plan = DeskSequencing.compute(state, now: now)
        var exact: [MyQueue.Entry] = [], topics: [MyQueue.Entry] = [], brought: [String: String] = [:]
        for item in state.items {
            guard let entry = MyQueue.causalEntry(item), let wait = entry.step.causalWait,
                  known.isEmpty || known[MyQueue.causalPrefix(item.handle, wait)] == nil,
                  wait.trigger.time.map({ end in DeskClock.parseISO(row.at).map { $0 <= end } == true }) ?? true,
                  let since = DeskClock.parseISO(wait.since), !MyQueue.isOver(entry, at: now) else { continue }
            do {
                var shapes: [DeskWaitRow] = []
                for shape in wait.trigger.rows where shape.hearsWords {
                    if try await DeskWaitReading.came(shape, in: row, since: since, afterRow: wait.sinceRow, dataRoot: root) != nil { shapes.append(shape) }
                }
                guard !shapes.isEmpty, !authorizedOnly || Self.authorized(entry.step, for: row, in: root),
                      plan.byHandle[item.handle]?.isReady == true else { continue }
                if authorizedOnly { brought[item.handle] = shapes.map(\.words).joined(separator: " and ") }
                if shapes.contains(where: { $0.subject == nil }) { exact.append(entry) } else { topics.append(entry) }
            } catch {
                nativeLog("Could not check message wait %@: %@", entry.name, error.localizedDescription)
            }
        }
        return (exact, topics, brought)
    }

    func words(for row: Experience, in state: DeskState, reader: Turn, flow: (any ContextTurnPreparing)?, opening: Bool) async -> String {
        guard !reader.untrustedSteering else { return "" }
        let matches = await Self.matches(row, in: state, root: root, authorizedOnly: true)
        var entries = matches.exact
        let topics = matches.topics
        if !topics.isEmpty, let words = row.face?.words.trimmedNonEmpty {
            do {
                var known = try await Self.decisions(for: row.id, in: root)
                let missing = topics.filter { entry in
                    guard let wait = entry.step.causalWait else { return false }
                    return known[MyQueue.causalPrefix(entry.item.handle, wait)] == nil
                }
                let read = try await Self.weigh(missing, words: words, id: row.id, in: root, flow: flow, selected: .reader)
                known.merge(read) { first, _ in first }
                self.state.withLock { state in
                    for (key, decision) in known where decision != .release { state.considered[key, default: []].insert(row.id) }
                }
                entries += topics.filter { entry in
                    guard let wait = entry.step.causalWait else { return false }
                    return known[MyQueue.causalPrefix(entry.item.handle, wait)] == .reader
                }
            } catch {
                nativeLog("Message waits could not be weighed: %@", error.localizedDescription)
            }
        }
        return present(entries, brought: matches.brought, opening: opening)
    }

    func joined(_ offer: ChatTurnSteering.Offer, session: String, reader: Turn, flow: (any ContextTurnPreparing)?) async -> String {
        guard let author = offer.turn.messageAttribution, author.isCorrespondent else { return "" }
        var evidence = [Experience.Ref(source: "conversation", id: session), .init(source: "door", id: author.relay.surface)]
        if author.speaker == .owner, let link = MessageDelivery.answering(offer.turn.rows.inHand) { evidence.append(link) }
        var row = Experience(id: ExperienceStore.joinedMessagePrefix + offer.turn.run, kind: .heard, evidence: evidence,
            face: TurnRunner.face(offer.arrival.words, [], from: author.heardFrom), steeredBy: reader.steeringStamp() + offer.turn.steeringStamp())
        row.attribution = author
        row.heardAccess = reader.fileAccessCeiling
        row.at = NativeTimestampFormat.fractionalZulu(Date())
        take(row, opening: false)
        do {
            let desk = try await DeskStore(dataRoot: root).liveState()
            return await words(for: row, in: desk, reader: reader, flow: flow, opening: false)
        } catch {
            nativeLog("Could not read waits for joined message: %@", error.localizedDescription)
            return ""
        }
    }
}
