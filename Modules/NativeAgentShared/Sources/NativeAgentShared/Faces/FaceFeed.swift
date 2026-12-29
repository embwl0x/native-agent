import Foundation
import Observation
import Synchronization
// Blueprint: | `FaceFeed.swift` | `FeedValue`, what a feed carries, and `FaceValue`, one that may cross to the other process; publish finished slots together, tell a turn only to who shows its conversation (`show`, `leave`), report slots removed or omitted by a full replacement to `removed`, let go of a slot when the last view it belongs to releases it or nothing ever read it, stand on values a window kept until the body posts its own settled one, keep what the body last said when it has gone, less what was live (`disconnect`), replay to connection sinks and honor remote applied-frame barriers |

public enum FaceKey: Hashable, Sendable, Codable {
    case sessions
    case session(String)
    case sessionNavigation
    case sessionSearch(UUID)
    case page(String)
    case pageTitle(String)
    case turn(session: String)
    case turns
    case counts
    case settings
    case inspector(after: Date?)
    case inspectorReplay(day: Date)
    case layout
    case conversation(session: String)
    case agentScreen(room: String, scope: String?)
    case palette(UUID)
    case palettePassages(UUID)
    case deskDiagnostics
    case workDetail(kind: String, id: String)
    case contacts
    case contactThread(String)
    case helpers
    case helperRuns(String)
    case makeShelf
    case makePreview(reference: String, version: String)
    case senseView
    case knowledgeGraph
    case cognition
    case contextFlowHealth
    case mood
    case run(String)
    case onboarding
    case contextReceipt(session: String)
    case macControl
    case voice(UUID)
    case readAloud
    case unsentSpeech
    case microphone

    fileprivate var isLive: Bool {
        switch self {
        case .turns, .voice, .readAloud, .microphone, .macControl: true
        default: turnSession != nil
        }
    }

    fileprivate var turnSession: String? {
        switch self {
        case .turn(let session): session
        case .page(let page): PageFaceKey.turnStepsSession(page)
        default: nil
        }
    }
}

public protocol FeedValue: Sendable, Equatable {}

public protocol FaceValue: FeedValue, Codable {}

public struct AnyFaceValue: Sendable {
    public let base: any FeedValue
    private let equals: @Sendable (any FeedValue) -> Bool

    public init<Value: FeedValue>(_ value: Value) {
        base = value
        equals = { other in (other as? Value) == value }
    }

    public func same(as other: AnyFaceValue) -> Bool { equals(other.base) }
}

public struct FaceBatch: Sendable, Codable {
    public var values: [FaceKey: AnyFaceValue] = [:]
    public var barriers: [UUID] = []
    public var removals: Set<FaceKey> = []
    public var epoch: UUID?
    public var sequence: UInt64 = 0
    public var replacesAll = false
    public var isEmpty: Bool { values.isEmpty && barriers.isEmpty && removals.isEmpty && !replacesAll }
    public init() {}
}

public actor FaceFeedSource {
    private var pending = FaceBatch()
    private var retained = FaceBatch()
    private var reads: [FaceKey: LatestRead] = [:]
    private var turnViewers: [UUID: String] = [:]
    private var sinks: [UUID: FaceFeedSinkState] = [:]
    private var remoteBarriers: [UUID: FaceRemoteBarrier] = [:]
    private let signal: AsyncStream<Void>.Continuation
    public nonisolated let arrivals: AsyncStream<Void>

    public init() {
        (arrivals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func post<Value: FeedValue>(_ value: Value, at key: FaceKey) {
        reads[key]?.write {}
        publish(value, at: key)
    }

    public func post(_ values: [FaceKey: AnyFaceValue]) {
        publish { change in
            for (key, value) in values {
                reads[key]?.write {}
                stage(value, at: key, into: &change)
            }
        }
    }

    public func read<Value: Sendable, Projection: FeedValue>(
        at key: FaceKey, _ load: @Sendable () async throws -> (Value, Projection)
    ) async rethrows -> Value {
        let latest = reads[key] ?? LatestRead()
        reads[key] = latest
        let (value, _) = try await latest.read(load, publish: { self.publish($0.1, at: key) })
        return value
    }

    private func publish<Value: FeedValue>(_ value: Value, at key: FaceKey) {
        publish { stage(AnyFaceValue(value), at: key, into: &$0) }
    }

    private func stage(_ value: AnyFaceValue, at key: FaceKey, into change: inout FaceBatch) {
        if let previous = retained.values[key], previous.same(as: value) { return }
        retained.values[key] = value
        if isTold(key) { tell(value, at: key, into: &change) }
    }

    private func tell(_ value: AnyFaceValue, at key: FaceKey, into change: inout FaceBatch) {
        pending.values[key] = value
        pending.removals.remove(key)
        change.values[key] = value
    }

    private func isTold(_ key: FaceKey) -> Bool {
        guard let session = key.turnSession else { return true }
        return turnViewers.values.contains(session)
    }

    public func show(turnOf session: String, to viewer: UUID) {
        let shown = turnViewers.values.contains(session)
        turnViewers[viewer] = session
        guard !shown else { return }
        publish { change in
            for (key, value) in retained.values where key.turnSession == session { tell(value, at: key, into: &change) }
        }
    }

    public func leave(_ viewer: UUID) {
        guard let session = turnViewers.removeValue(forKey: viewer), !turnViewers.values.contains(session) else { return }
        withdraw(retained.values.keys.filter { $0.turnSession == session })
    }

    private func publish(_ prepare: (inout FaceBatch) -> Void) {
        let wasEmpty = pending.isEmpty
        var change = FaceBatch()
        prepare(&change)
        guard !change.isEmpty else { return }
        forward(change)
        if wasEmpty { signal.yield() }
    }

    public func take() -> FaceBatch {
        defer { pending = FaceBatch() }
        return pending
    }

    public func remove(_ key: FaceKey) {
        reads.removeValue(forKey: key)?.write {}
        guard retained.values.removeValue(forKey: key) != nil, isTold(key) else { return }
        withdraw([key])
    }

    private func withdraw(_ keys: [FaceKey]) {
        guard !keys.isEmpty else { return }
        let wasEmpty = pending.isEmpty
        for key in keys { pending.values.removeValue(forKey: key) }
        pending.removals.formUnion(keys)
        var change = FaceBatch()
        change.removals.formUnion(keys)
        forward(change)
        if wasEmpty { signal.yield() }
    }

    public func attachSink() -> FaceFeedSink {
        let id = UUID()
        let (batches, continuation) = AsyncThrowingStream<PendingFaceFrame, Error>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.detachSink(id, cause: FaceWireError.disconnected) }
        }
        sinks[id] = FaceFeedSinkState(continuation: continuation)
        var base = retained
        base.values = base.values.filter { isTold($0.key) }
        base.replacesAll = true
        deliver(base, to: id)
        return FaceFeedSink(epoch: id, frames: batches)
    }

    public func detachSink(_ epoch: UUID, cause: any Error = FaceWireError.disconnected) {
        sinks.removeValue(forKey: epoch)?.continuation.finish(throwing: cause)
        let waiting = remoteBarriers.filter { $0.value.epoch == epoch }
        for (id, barrier) in waiting {
            remoteBarriers.removeValue(forKey: id)
            barrier.continuation?.resume(throwing: cause)
        }
    }

    @discardableResult public func flush(sink epoch: UUID) async throws -> UUID {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let sink = sinks[epoch] else { throw FaceWireError.disconnected }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                remoteBarriers[id] = FaceRemoteBarrier(epoch: epoch, sequence: sink.sequence, continuation: continuation)
                var batch = FaceBatch()
                batch.barriers = [id]
                deliver(batch, to: epoch)
            }
        } onCancel: {
            Task { await self.cancelRemoteBarrier(id) }
        }
        return id
    }

    public func applied(epoch: UUID, sequence: UInt64, barriers ids: [UUID]) throws {
        guard let sink = sinks[epoch] else {
            throw WireFailure(code: "frame_receipt_epoch", message: "The applied frame's connection is not attached.",
                              cause: "Epoch \(epoch); sequence \(sequence)", effects: .none)
        }
        guard sequence < sink.sequence else {
            throw WireFailure(code: "frame_receipt_sequence", message: "The applied frame is not a delivered sequence.",
                cause: "Epoch \(epoch); received \(sequence), next \(sink.sequence)", effects: .none)
        }
        guard !ids.isEmpty, Set(ids).count == ids.count, ids.allSatisfy({ id in
            guard let barrier = remoteBarriers[id] else { return false }
            return barrier.epoch == epoch && barrier.sequence <= sequence
        }) else {
            throw WireFailure(code: "frame_receipt_barriers", message: "The applied frame names no barrier, or a duplicate or unheld one.",
                cause: "Epoch \(epoch); sequence \(sequence); barriers " + ids.map(\.uuidString).joined(separator: ","), effects: .none)
        }
        for id in ids { remoteBarriers.removeValue(forKey: id)?.continuation?.resume() }
    }

    private func cancelRemoteBarrier(_ id: UUID) {
        guard var barrier = remoteBarriers[id] else { return }
        let continuation = barrier.continuation
        barrier.continuation = nil
        remoteBarriers[id] = barrier
        continuation?.resume(throwing: CancellationError())
    }

    private func forward(_ batch: FaceBatch) {
        for id in Array(sinks.keys) { deliver(batch, to: id) }
    }

    private func deliver(_ batch: FaceBatch, to epoch: UUID) {
        guard var sink = sinks[epoch] else { return }
        if sink.tail?.merge(batch) == true { return }
        let (next, overflow) = sink.sequence.addingReportingOverflow(1)
        guard !overflow else { detachSink(epoch, cause: FaceWireError.invalidFeedOrder); return }
        var frame = batch
        frame.epoch = epoch
        frame.sequence = sink.sequence
        let pending = PendingFaceFrame(frame)
        sink.tail = pending
        sink.sequence = next
        sinks[epoch] = sink
        sink.continuation.yield(pending)
    }
}

@MainActor @Observable
public final class FaceSlot {
    public private(set) var value: AnyFaceValue?
    @ObservationIgnored private var current: AnyFaceValue?
    @ObservationIgnored fileprivate var isRead = false
    private let selections = NSMapTable<NSString, AnyObject>.weakToWeakObjects()

    fileprivate init() {}

    fileprivate func apply(_ next: AnyFaceValue) {
        if let value, value.same(as: next) { return }
        settle(next)
    }

    fileprivate func settle(_ next: AnyFaceValue) {
        current = next
        value = next
        refreshSelections(next)
    }

    fileprivate func clear() {
        guard value != nil || current != nil else { return }
        current = nil
        value = nil
        refreshSelections(nil)
    }

    private func refreshSelections(_ value: AnyFaceValue?) {
        for case let selection as any FaceSelectionBox in selections.objectEnumerator()?.allObjects ?? [] {
            selection.refresh(value)
        }
    }

    private nonisolated subscript<Value, Part>(_ selection: FaceSelection<Value, Part>) -> FaceSelection<Value, Part> {
        access(keyPath: \.[selection])
        return selection
    }

    public func select<Value: FeedValue, Part: Equatable>(_ name: String, as type: Value.Type,
                                                          _ part: @escaping (Value?) -> Part) -> Part {
        self[selection(name, as: type, part)].part
    }

    public func selection<Value: FeedValue, Part: Equatable>(_ name: String, as type: Value.Type,
                                                             _ part: @escaping (Value?) -> Part) -> FaceSelection<Value, Part> {
        let key = name as NSString
        if let selection = selections.object(forKey: key) as? FaceSelection<Value, Part> { return selection }
        let selection = FaceSelection(name: key, part, from: current)
        selections.setObject(selection, forKey: selection.name)
        return selection
    }

    public func value<Value: FeedValue>(as type: Value.Type) -> Value? { value?.base as? Value }
}

@MainActor
private protocol FaceSelectionBox: AnyObject {
    func refresh(_ value: AnyFaceValue?)
}

@MainActor @Observable
public final class FaceSelection<Value: FeedValue, Part: Equatable>: NSObject, FaceSelectionBox {
    fileprivate let name: NSString
    public private(set) var part: Part
    @ObservationIgnored private let project: (Value?) -> Part

    init(name: NSString, _ project: @escaping (Value?) -> Part, from value: AnyFaceValue?) {
        self.name = name
        self.project = project
        part = project(value?.base as? Value)
    }

    func refresh(_ value: AnyFaceValue?) {
        let next = project(value?.base as? Value)
        if next != part { part = next }
    }
}

@MainActor
public final class FaceFeed {
    private var slots: [FaceKey: FaceSlot] = [:]
    private var holders: [FaceKey: Int] = [:]
    private var standing: Set<FaceKey> = []
    private var unsettled: [FaceKey: AnyFaceValue] = [:]
    private var remoteEpoch: UUID?
    private var remoteSequence: UInt64 = 0
    public var removed: ((FaceKey) -> Void)?

    public init() {}

    public init(source: FaceFeedSource, nextFrame: @escaping @MainActor () async -> Void) {
        Task { @MainActor [weak self, source] in
            for await _ in source.arrivals {
                await nextFrame()
                let batch = await source.take()
                guard let self else { return }
                self.apply(batch)
            }
        }
    }

    public func slot(_ key: FaceKey) -> FaceSlot {
        let slot = posted(key)
        slot.isRead = true
        return slot
    }

    public func hold(_ key: FaceKey) { holders[key, default: 0] += 1 }

    public func release(_ key: FaceKey) {
        guard let count = holders[key] else { return }
        holders[key] = count > 1 ? count - 1 : nil
        if count == 1 {
            slots[key] = nil
            letGo(key)
        }
    }

    public func stand(_ values: [FaceKey: AnyFaceValue]) {
        for (key, value) in values where slots[key]?.value == nil {
            standing.insert(key)
            posted(key).apply(value)
        }
    }

    public func stands(_ key: FaceKey) -> Bool { standing.contains(key) }

    private func letGo(_ key: FaceKey) {
        standing.remove(key)
        unsettled[key] = nil
    }

    private func settles(_ value: any FeedValue) -> Bool {
        switch value {
        case let settings as SettingsFace: settings.hasReadPreferences
        case let navigation as SessionNavigationFace: navigation.hasLoadedIndex
        case let list as SessionListFace: !list.allIDs.isEmpty || !standing.contains(.sessionNavigation)
        case let conversation as ConversationFace: if case .waiting = conversation.state { false } else { true }
        default: true
        }
    }

    private func take(_ value: AnyFaceValue, at key: FaceKey) {
        if standing.contains(key) {
            guard settles(value.base) else { return unsettled[key] = value }
            letGo(key)
            posted(key).settle(value)
        } else { posted(key).apply(value) }
        if key == .sessionNavigation, let list = unsettled[.sessions] { take(list, at: .sessions) }
    }

    private func posted(_ key: FaceKey) -> FaceSlot {
        if let slot = slots[key] { return slot }
        let slot = FaceSlot()
        slots[key] = slot
        return slot
    }

    private func apply(_ batch: FaceBatch) {
        var gone = batch.removals
        if batch.replacesAll { gone.formUnion(slots.keys) }
        gone.subtract(batch.values.keys)
        for key in batch.removals { letGo(key) }
        gone.subtract(standing)
        if batch.replacesAll { for (key, slot) in slots where !standing.contains(key) { slot.clear() } }
        for key in batch.removals { slots[key]?.clear() }
        for (key, value) in batch.values { take(value, at: key) }
        for key in gone where slots[key]?.isRead == false { slots[key] = nil }
        if let removed { gone.forEach(removed) }
    }

    public func applyRemoteFrame(_ frame: [FaceBatch]) throws {
        var pending: CountsFace?
        func flushCounts() {
            if let pending { slot(.counts).apply(AnyFaceValue(pending)) }
            pending = nil
        }
        for batch in frame {
            try advance(batch)
            if batch.replacesAll || !batch.removals.isEmpty || !batch.barriers.isEmpty {
                flushCounts()
                apply(batch)
            } else if let value = batch.values[.counts] {
                guard let counts = value.base as? CountsFace else { throw FaceWireError.invalidFeedOrder }
                if let previous = pending, previous.waiting != counts.waiting
                    || previous.statuses.toastQueues != counts.statuses.toastQueues {
                    flushCounts()
                }
                pending = counts
                for (key, other) in batch.values where key != .counts { take(other, at: key) }
            } else {
                apply(batch)
            }
        }
        flushCounts()
    }

    private func advance(_ batch: FaceBatch) throws {
        guard let epoch = batch.epoch else { throw FaceWireError.invalidFeedOrder }
        let (expected, overflow) = remoteSequence.addingReportingOverflow(1)
        guard !overflow, batch.sequence == expected,
              remoteEpoch == epoch || (remoteEpoch == nil && batch.replacesAll) else { throw FaceWireError.invalidFeedOrder }
        remoteEpoch = epoch
        remoteSequence = batch.sequence
    }

    public func disconnect() {
        for (key, slot) in slots {
            if key.isLive { slot.clear() } else if let still = slot.value.flatMap(Self.atRest) { slot.apply(still) }
        }
        standing.removeAll()
        unsettled.removeAll()
        remoteEpoch = nil
        remoteSequence = 0
    }

    private static func atRest(_ value: AnyFaceValue) -> AnyFaceValue? {
        switch value.base {
        case var list as SessionListFace:
            list.working = []
            return AnyFaceValue(list)
        case let row as SessionRowFace where row.isRunning:
            return AnyFaceValue(SessionRowFace(title: row.title, preview: row.preview, surface: row.surface, date: row.date, isUnread: row.isUnread,
                                               isPinned: row.isPinned, isRunning: false, isPresent: row.isPresent, issue: row.issue))
        default: return nil
        }
    }
}

public struct FaceFeedSink: Sendable {
    public let epoch: UUID
    fileprivate let frames: AsyncThrowingStream<PendingFaceFrame, Error>
    public var batches: some AsyncSequence<FaceBatch, any Error> {
        frames.map { try $0.take() }
    }
}

fileprivate final class PendingFaceFrame: Sendable {
    private let frame: Mutex<FaceBatch?>

    init(_ batch: FaceBatch) { frame = Mutex(batch) }

    func take() throws -> FaceBatch {
        try frame.withLock { frame in
            guard let batch = frame else { throw FaceWireError.invalidFeedOrder }
            frame = nil
            return batch
        }
    }

    func merge(_ change: FaceBatch) -> Bool {
        guard !change.replacesAll, change.barriers.isEmpty, change.removals.isEmpty,
              change.values.count == 1, let (key, value) = change.values.first else { return false }
        return frame.withLock { frame in
            guard frame?.replacesAll == false, frame?.barriers.isEmpty == true,
                  frame?.removals.isEmpty == true else { return false }
            if let previous = frame?.values[key], !Self.supersedes(previous.base, with: value.base) { return false }
            frame?.values[key] = value
            return true
        }
    }

    private static func supersedes(_ previous: any FeedValue, with next: any FeedValue) -> Bool {
        if let prior = previous as? TurnFace, let next = next as? TurnFace { return next.supersedesPreview(of: prior) }
        if previous is ConversationFace, next is ConversationFace { return true }
        guard var partial = previous as? VoiceFace, let next = next as? VoiceFace,
              partial.phase == .listening, partial.state == .ready else { return false }
        partial.text = next.text
        partial.segments = next.segments
        return partial == next
    }
}

private struct FaceFeedSinkState {
    let continuation: AsyncThrowingStream<PendingFaceFrame, Error>.Continuation
    var tail: PendingFaceFrame?
    var sequence: UInt64 = 1
}

private struct FaceRemoteBarrier {
    let epoch: UUID
    let sequence: UInt64
    var continuation: CheckedContinuation<Void, Error>?
}
