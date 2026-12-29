import AppKit
import DeskCore
@unsafe @preconcurrency import EventKit
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `GrantedSenses.swift` | `GrantedSenses`: each source the user granted (calendar, reminders, mail, Messages, shared folders) is listened to from the grant on, read when it changes and closed the moment the grant is off; a watch over the same source hears only what the sense did not; it says which source it cannot read now, since when and why, and once that one was taken away |

public actor GrantedSenses {
    public static let shared = GrantedSenses()

    struct DidRead: BodySignal {}
    struct FailingDidChange: BodySignal {}

    enum Source: String, CaseIterable, Sendable {
        case calendar, reminders, mail, messages, files

        var name: String {
            switch self {
            case .calendar: "Calendar"
            case .reminders: "Reminders"
            case .mail: "Mail"
            case .messages: "Messages"
            case .files: "Shared folders"
            }
        }
    }

    struct Sense: Hashable, Sendable {
        let source: Source
        var folder: WorkspaceRecord?

        var key: String { folder.map { source.rawValue + "-" + SHA256Hex.of(utf8: $0.id).prefix(16) } ?? source.rawValue }
        var name: String { folder.map { "the shared folder " + $0.name } ?? source.name }
    }

    enum Gate: Sendable, Equatable { case open, off, unknown(String) }

    struct Heard: Sendable {
        let names: Set<String>

        func covers(_ row: [String: JSONValue]) -> Bool {
            guard !names.isEmpty else { return false }
            let ids = row.compactMap { key, value in key == "id" || key == "guid" || key.hasSuffix("_id") ? value.stringValue : nil }
            return ids.isEmpty || ids.contains(where: names.contains)
        }
    }

    struct Failure: Sendable {
        let sense: Sense
        let since: Date
        let words: String
    }

    private struct Ear {
        let id: UUID
        let sense: Sense
        let task: Task<Void, Never>
    }

    private var ears: [String: Ear] = [:]
    private var unreadable: [String: String] = [:]
    private(set) var failing: [String: Failure] = [:] {
        didSet { if oldValue.mapValues(\.words) != failing.mapValues(\.words) { NotificationCenter.default.post(FailingDidChange()) } }
    }
    private var readings: [String: Task<Void, Never>] = [:]
    private var heard: [Source: [String: Int]] = [:]
    private var asked: [String: Int] = [:]
    private var told = 0
    private let unreadRead = LatestRead()
    private var unread: (root: URL, stamps: [SnapshotTailOpLog.FileStamp], count: Int)?

    func unreadConversations(dataRoot root: URL) async throws -> Int {
        let reader = try AbilityStore(dataRoot: root).path(id: "native-messages")
        let files = [Self.messagesFile, URL(fileURLWithPath: Self.messagesFile.path + "-wal"), reader,
                     root.appendingPathComponent("trust/policy.json"), root.appendingPathComponent("security/mac_integration_permissions.json")]
        let stamps = files.compactMap { SnapshotTailOpLog.fileStamp($0) }
        if let unread, unread.root == root, unread.stamps == stamps { return unread.count }
        let ticket = unreadRead.begin()
        defer { unreadRead.retire(ticket) }
        let answer = try await Self.messagesAnswer(["unread_only": .bool(true), "fields": .array([]), "limit": .int(1)], dataRoot: root)
        guard let total = answer["total"]?.exactIntegerValue, total >= 0 else { throw PersistenceCoreError.ioFailure("Messages gave no count.") }
        if stamps.count == files.count, files.compactMap({ SnapshotTailOpLog.fileStamp($0) }) == stamps {
            unreadRead.publish(ticket) { unread = (root, stamps, total) }
        }
        return total
    }

    public func observe(dataRoot: URL) async {
        let root = dataRoot.standardizedFileURL
        await EventDeadlinePhysiology.refreshOnChanges(
            paths: ["security/mac_integration_permissions.json", "connectors/workspaces.json", "trust/policy.json"]
                .map { root.appendingPathComponent($0) },
            notifications: [NSApplication.didBecomeActiveNotification, MacIntegrationPermissionStore.DidChange.name,
                            MacIntegrationFacade.SystemStatusesDidChange.name]) {
            await self.follow(dataRoot: root)
        }
        for key in Array(ears.keys) { close(key) }
    }

    func heard(by watch: String, reading action: String, comparing: Bool, dataRoot: URL) async -> Heard {
        guard let source = Source.allCases.first(where: { action.hasPrefix($0.rawValue + ".") }) else { return Heard(names: []) }
        let sense = Sense(source: source), root = dataRoot.standardizedFileURL
        if comparing, source != .files, isOpen(sense, dataRoot: root) { await take(sense, dataRoot: root) }
        let last = asked.updateValue(told, forKey: watch) ?? 0
        guard comparing else { return Heard(names: []) }
        return Heard(names: Set((heard[source] ?? [:]).filter { $0.value > last }.keys))
    }

    private func follow(dataRoot root: URL) async {
        guard !Task.isCancelled else { return }
        var wanted = Source.allCases.filter { $0 != .files }.map { Sense(source: $0) }
        do {
            let shared = try ConnectorRegistryActions.listWorkspaces(root: root)
                .filter { $0.permissions.contains("read") }.map { Sense(source: .files, folder: $0) }
            wanted += shared
            for ear in ears.values where ear.sense.folder != nil && !shared.contains(where: { $0.key == ear.sense.key }) {
                close(ear.sense.key)
                try await lose(ear.sense, dataRoot: root)
            }
            guard !Task.isCancelled else { return }
            try Self.forgetFolders(besides: shared, dataRoot: root)
            unreadable[Source.files.rawValue] = nil
        } catch { say("Shared folders could not be read: " + error.localizedDescription, about: Source.files.rawValue) }
        guard !Task.isCancelled else { return }
        let keys = Set(wanted.map(\.key))
        for key in Array(ears.keys) where !keys.contains(key) { close(key) }
        failing = failing.filter { keys.contains($0.key) }
        for sense in wanted {
            guard !Task.isCancelled else { return }
            switch Self.gate(sense, dataRoot: root) {
            case .open:
                unreadable[sense.key] = nil
                if ears[sense.key]?.sense == sense { continue }
                close(sense.key)
                open(sense, dataRoot: root)
            case .off:
                close(sense.key)
                failing[sense.key] = nil
                do { try await lose(sense, dataRoot: root) }
                catch { say(sense.name + " kept no mark that its grant is off: " + error.localizedDescription, about: sense.key) }
            case .unknown(let reason):
                close(sense.key)
                say(sense.name + " is not followed: " + reason, about: sense.key)
            }
        }
    }

    private func lose(_ sense: Sense, dataRoot root: URL) async throws {
        guard !Task.isCancelled, Self.gate(sense, dataRoot: root) == .off,
              var held = try Self.held(sense, dataRoot: root), held.resting != true else { return }
        try await Attention.postChecked(Happening(.body, subject: "sense:" + sense.key, door: sense.source.rawValue, who: "self",
            words: "I no longer hear \(sense.name): what let me read it was taken away.",
            once: "granted:\(sense.key):\(held.generation):lost"), dataRoot: root)
        guard try Self.held(sense, dataRoot: root) == held else { return }
        held.resting = true
        held.supplements = nil
        held.telling = nil
        try Self.keep(held, of: sense, dataRoot: root)
    }

    private func say(_ words: String, about key: String) {
        guard unreadable.updateValue(words, forKey: key) != words else { return }
        ModuleLog.app("[senses] %@", words)
    }

    private func open(_ sense: Sense, dataRoot root: URL) {
        let id = UUID()
        ears[sense.key] = Ear(id: id, sense: sense, task: Task(priority: .utility) { await self.listen(sense, ear: id, dataRoot: root) })
    }

    private func close(_ key: String) {
        ears.removeValue(forKey: key)?.task.cancel()
        if key == Source.messages.rawValue { unreadRead.write { unread = nil } }
    }

    private func listen(_ sense: Sense, ear: UUID, dataRoot root: URL) async {
        var went = false
        if let folder = sense.folder {
            went = await listen(to: folder, sense: sense, dataRoot: root)
        } else {
            let calendars = sense.source == .calendar || sense.source == .reminders ? EKEventStore() : nil
            defer { withExtendedLifetime(calendars) {} }
            let file: URL? = switch sense.source {
            case .mail: Self.mailIndex()
            case .messages: Self.messagesFile
            default: nil
            }
            await EventDeadlinePhysiology.refreshOnChanges(
                paths: file.map { [$0, URL(fileURLWithPath: $0.path + "-wal")] } ?? [],
                notifications: calendars == nil ? [] : [.EKEventStoreChanged, .NSCalendarDayChanged],
                debounceDelay: .seconds(1)) {
                await self.take(sense, dataRoot: root)
            }
        }
        guard ears[sense.key]?.id == ear else { return }
        ears[sense.key] = nil
        if went { await follow(dataRoot: root) }
    }

    private func listen(to folder: WorkspaceRecord, sense: Sense, dataRoot root: URL) async -> Bool {
        do {
            guard try await tell(sense, dataRoot: root) else { return false }
            let path = try Self.canonical(folder.path), identity = try Self.identity(ofFolder: path)
            var held = try Self.held(sense, dataRoot: root) ?? Held(readAt: Date())
            if held.resting == true || held.folder.map({ $0 != identity }) ?? false { held = Held(readAt: Date()) }
            guard let events = SharedFolderEvents(folder: path, since: held.event) else {
                throw PartCallError(code: "folder_not_followed", message: "macOS did not start following \(folder.name).")
            }
            defer { events.cancel() }
            if held.event == nil || held.folder == nil {
                held.event = held.event ?? events.from
                held.folder = identity
                try Self.keep(held, of: sense, dataRoot: root)
            }
            failing[sense.key] = nil
            var unread = SharedFolderEvents.Batch()
            for await batch in events.batches {
                unread.take(batch)
                if unread.went {
                    guard (try? Self.identity(ofFolder: Self.canonical(folder.path))) == identity else {
                        try Self.forget(sense, dataRoot: root)
                        return true
                    }
                    unread.went = false
                }
                do {
                    guard try await tell(sense, dataRoot: root) else { return false }
                    let news = try Self.folderNews(unread, folder: folder, sense: sense, dataRoot: root)
                    guard try await settle(news, of: sense, dataRoot: root) else { return false }
                    unread = .init()
                } catch { failed(error, sense: sense, dataRoot: root) }
            }
        } catch { failed(error, sense: sense, dataRoot: root) }
        return false
    }

    private func isOpen(_ sense: Sense, dataRoot root: URL) -> Bool {
        !Task.isCancelled && Self.gate(sense, dataRoot: root) == .open
    }

    private func take(_ sense: Sense, dataRoot root: URL) async {
        let before = readings[sense.key]
        let reading = Task(priority: .utility) {
            await before?.value
            await self.read(sense, dataRoot: root)
        }
        readings[sense.key] = reading
        await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }

    private func read(_ sense: Sense, dataRoot root: URL) async {
        do {
            guard try await tell(sense, dataRoot: root) else { return }
            let held = try Self.held(sense, dataRoot: root)
            guard let reading = try await Self.read(sense, held: held, dataRoot: root) else { return }
            var news = Self.compare(reading, held: held, sense: sense)
            if let held, !news.changes.isEmpty {
                let observed = Set(news.changes.compactMap(\.effect))
                let own = try await ActConsequences.recognize(observed, since: reading.actsSince ?? held.readAt, dataRoot: root)
                news.changes.removeAll { $0.effect.map(own.contains) == true }
            }
            _ = try await settle(news, of: sense, dataRoot: root)
        } catch { failed(error, sense: sense, dataRoot: root) }
    }

    private func settle(_ news: News, of sense: Sense, dataRoot root: URL) async throws -> Bool {
        guard isOpen(sense, dataRoot: root) else { return false }
        var next = news.next
        let telling = Self.happenings(news, of: sense, keeping: &next)
        if news.changed || !telling.isEmpty {
            next.telling = telling.isEmpty ? nil : telling
            try Self.keep(next, of: sense, dataRoot: root)
        }
        if !news.heard.isEmpty {
            told += 1
            for name in news.heard { heard[sense.source, default: [:]][name] = told }
        }
        guard try await tell(sense, dataRoot: root) else { return false }
        failing[sense.key] = nil
        if sense.source != .files, news.changed || (sense.source == .messages && unread != nil) {
            NotificationCenter.default.post(DidRead())
        }
        return true
    }

    private func tell(_ sense: Sense, dataRoot root: URL) async throws -> Bool {
        guard isOpen(sense, dataRoot: root) else { return false }
        guard let pending = try Self.held(sense, dataRoot: root), pending.telling != nil || pending.supplements != nil else { return true }
        for happening in pending.telling ?? [] {
            guard isOpen(sense, dataRoot: root) else { return false }
            try await Attention.postChecked(happening, dataRoot: root)
        }
        for (record, items) in Dictionary(grouping: (pending.supplements ?? []).filter { $0.target.row != nil }, by: { $0.target.record }) {
            guard isOpen(sense, dataRoot: root) else { return false }
            try await Attention.enrich(record, summaries: items.map { ($0.target.index, $0.summary) }, dataRoot: root)
        }
        if pending.telling != nil {
            await PartWakeCoordinator.shared.changed("source.changed:" + sense.source.rawValue, dataRoot: root)
        }
        guard var held = try Self.held(sense, dataRoot: root), held == pending else { return isOpen(sense, dataRoot: root) }
        held.supplements = nil
        held.telling = nil
        try Self.keep(held, of: sense, dataRoot: root)
        return isOpen(sense, dataRoot: root)
    }

    private func failed(_ error: Error, sense: Sense, dataRoot root: URL) {
        guard !(error is CancellationError), isOpen(sense, dataRoot: root) else { return }
        ModuleLog.app("[senses] %@ could not be read: %@", sense.name, error.localizedDescription)
        failing[sense.key] = Failure(sense: sense, since: failing[sense.key]?.since ?? Date(), words: error.localizedDescription)
    }
}
