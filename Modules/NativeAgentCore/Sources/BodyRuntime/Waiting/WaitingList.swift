import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `WaitingList.swift` | `WaitingList`, the one owner of what waits on the user: approvals, Inbox asks, Desk items, jobs, iPhone pairing and other agents' sessions held apart, a change reading its own source again, one publication, and the sources it could not read named beside what it holds; it has the owners put right a card its approval has no card for or has already settled, and a Desk question its approval answered |

public actor WaitingList {
    enum Source: String, CaseIterable, Sendable {
        case approvals = "Approvals", inbox = "Inbox", desk = "Desk", jobs = "Jobs", phone = "iPhone pairing", agents = "Other agents"
    }

    public struct Reading: Sendable {
        public var face = WaitingFace()
        public var approvals: Result<[ApprovalRecord], Error> = .success([])
        public var inbox: Result<[InboxItemRecord], Error> = .success([])
    }

    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = WaitingList
        public init() {}
    }

    struct Held: Sendable {
        var approvals: [ApprovalRecord]?
        var notUserAnswers: Set<String> = []
        var matters: [Experience] = []
        var items: [InboxItemRecord] = []
        var desk: [DeskItem] = []
        var answered: Set<String> = []
        var jobs: [AgentJob] = []
        var phones: [PairedPhoneAuthority.Phone] = []
        var pairedElsewhere = false
        var presences: [Presence] = []
        var failures: [Source: any Error] = [:]
        var answersFailure: (any Error)?
    }

    private static let owners = Mutex([URL: WaitingList]())

    public static func at(_ root: URL) -> WaitingList {
        let key = root.standardizedFileURL
        return owners.withLock { owners in
            if let owner = owners[key] { return owner }
            let owner = WaitingList(dataRoot: key)
            owners[key] = owner
            return owner
        }
    }

    public nonisolated let dataRoot: URL
    public nonisolated let approvals: ApprovalsFacade
    private var held = Held()
    private var deviceSync: DeviceSync?
    private var pending = Set(Source.allCases)
    private var reading: Task<Void, Never>?
    private var published = Reading()
    private var mended: Set<String> = []
    private var questions = Questions()
    private var watches: [Task<Void, Never>] = []
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]

    private var phonesURL: URL { dataRoot.appendingPathComponent("paired_phones.json") }

    private init(dataRoot: URL) {
        self.dataRoot = dataRoot
        approvals = ApprovalsFacade(dataRoot: dataRoot)
    }

    public func current() async -> Reading {
        await watch()
        while !pending.isEmpty || reading != nil {
            let task = reading ?? Task { await self.read() }
            reading = task
            await task.value
        }
        return published
    }

    @discardableResult
    public func refresh() async -> Reading {
        pending = Set(Source.allCases)
        return await current()
    }

    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield()
            continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    func bind(_ sync: DeviceSync) async {
        deviceSync = sync
        pending.insert(.phone)
        await changed(.desk)
    }

    func changed(_ source: Source) async {
        pending.insert(source)
        _ = await current()
    }

    private func read() async {
        while !pending.isEmpty {
            var sources = pending
            pending = []
            if sources.contains(.jobs) { sources.insert(.agents) }
            let previous = held.notUserAnswers
            for source in Source.allCases where sources.contains(source) {
                do {
                    try await read(source)
                    if source == .approvals, held.notUserAnswers != previous { sources.insert(.desk) }
                    held.failures[source] = nil
                } catch { held.failures[source] = error }
            }
            await publish()
        }
        reading = nil
    }

    private func read(_ source: Source) async throws {
        switch source {
        case .approvals:
            let filed = try await approvals.list()
            held.approvals = filed
            held.notUserAnswers = Set(filed.lazy.filter(\.excludesUserAnswer).map(\.id))
        case .inbox: (held.matters, held.items) = try await ForPerson.at(dataRoot).inboxReading()
        case .desk:
            held.desk = try await DeskStore(dataRoot: dataRoot).liveState().items
            await deviceSync?.evaluateNeedsUser(items: held.desk, excluding: held.notUserAnswers)
        case .jobs: held.jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        case .phone:
            held.pairedElsewhere = await deviceSync?.bridge.phonePairedElsewhere == true
            held.phones = try PairedPhoneAuthority.read(at: phonesURL)
        case .agents:
            let reading = await Presences.at(dataRoot).known()
            held.presences = questions.waiting(reading, jobs: held.jobs, root: dataRoot) { [weak self] in
                Task { await self?.chatChanged() }
            }
            if let why = reading.unread.values.first { throw JobDoorFailure(why) }
        }
    }

    private func chatChanged() async {
        questions.chatChanged()
        await changed(.agents)
    }

    private func publish() async {
        do {
            held.answered = try await answeredDeskItems()
            held.answersFailure = nil
        } catch { held.answersFailure = error }
        let list = Self.matters(held, dataRoot: dataRoot)
        let gaps = Source.allCases.compactMap { source in
            (held.failures[source] ?? (source == .inbox ? held.answersFailure : nil)).map { source.rawValue + ": " + NativeAppSecretRedactor.redactText($0.localizedDescription) }
        }
        let next = Reading(face: WaitingFace(matters: list.matters, unavailable: gaps, isRead: true),
                           approvals: held.failures[.approvals].map { .failure($0) } ?? .success(held.approvals ?? []),
                           inbox: held.failures[.inbox].map { .failure($0) } ?? .success(held.items))
        if !Self.same(published, next) {
            published = next
            for observer in observers.values { observer.yield() }
            NotificationCenter.default.post(DidChange(), subject: self)
        }
        await mend(list.owed)
    }

    private func mend(_ owed: Owed) async {
        let inbox = ApprovalInbox(root: dataRoot)
        for (approval, status) in owed.cards where mended.insert(approval + ":" + status).inserted { await inbox.showCard(approval) }
        for (question, approval) in owed.questions {
            do { try await ForPerson.at(dataRoot).answered(question, evidence: .init(source: Matter.approvals, id: approval)) }
            catch { nativeLog("[waiting] %@ could not be settled with approval %@: %@", question, approval, error.localizedDescription) }
        }
    }

    private static func same(_ left: Reading, _ right: Reading) -> Bool {
        left.face == right.face && (try? left.approvals.get()) == (try? right.approvals.get()) && (try? left.inbox.get()) == (try? right.inbox.get())
    }

    private func answeredDeskItems() async throws -> Set<String> {
        let waiting = Set(held.desk.compactMap { OwnerAttentionPolicy.waitsOnOwner($0, dataRoot: dataRoot) == true ? $0.handle : nil })
        guard !waiting.isEmpty else { return [] }
        var asked: [String: [Experience]] = [:]
        func take(_ questions: [Experience]) {
            for question in questions {
                for ref in question.evidence where ref.source == "desk" && waiting.contains(ref.id) {
                    asked[ref.id, default: []].append(question)
                }
            }
        }
        take(held.matters.filter { $0.face?.from == "needs_user" })
        if waiting.contains(where: { asked[$0] == nil }) {
            asked = [:]
            take(try await ForPerson.at(dataRoot).matters(from: "needs_user"))
        }
        return waiting.filter { handle in
            guard let questions = asked[handle], let latest = questions.max(by: { ($0.at, $0.id) < ($1.at, $1.id) }) else { return false }
            return !questions.contains(where: DeskNeedsUser.isOpen) && DeskNeedsUser.answerHolds(latest, excluding: held.notUserAnswers)
        }
    }

    private func watch() async {
        guard watches.isEmpty else { return }
        let desk = DeskStore(dataRoot: dataRoot)
        let files: [(Source, [URL])] = [
            (.approvals, [ApprovalInbox(root: dataRoot).approvalsPath]),
            (.desk, [desk.opsPath, desk.basePath, dataRoot.appendingPathComponent("memory/profile.json")]),
            (.jobs, [AgentJobStore(dataRoot: dataRoot).fileURL]),
            (.phone, [phonesURL]),
        ]
        for (source, paths) in files {
            for folder in Set(paths.map { $0.deletingLastPathComponent() }) {
                do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                catch { nativeLog("[waiting] %@ could not be made for its watch: %@", folder.path, error.localizedDescription) }
            }
            follow(EventDeadlinePhysiology.storeAndFileEvents(paths: paths), source)
        }
        follow(await ForPerson.at(dataRoot).changes(emitInitial: false), .inbox)
        follow(await Presences.at(dataRoot).changes(), .agents)
    }

    private func follow(_ changes: AsyncStream<Void>, _ source: Source) {
        watches.append(Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.changed(source)
            }
        })
    }
}
