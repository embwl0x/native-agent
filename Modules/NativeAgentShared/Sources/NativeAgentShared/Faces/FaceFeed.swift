import Foundation
import Observation
import Synchronization
// Blueprint: | `FaceFeed.swift` | Publish finished slots together, report slots removed or omitted by a full replacement to `removed`, replay to connection sinks and honor remote applied-frame barriers |

public enum FaceKey: Hashable, Sendable, Codable {
    case transcript(session: String)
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
    case deskPalette(UUID)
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
}

public protocol FaceValue: Sendable, Equatable, Codable {}

public struct AnyFaceValue: Sendable {
    public let base: any FaceValue
    private let equals: @Sendable (any FaceValue) -> Bool

    public init<Value: FaceValue>(_ value: Value) {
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
    private var sinks: [UUID: FaceFeedSinkState] = [:]
    private var remoteBarriers: [UUID: FaceRemoteBarrier] = [:]
    private let signal: AsyncStream<Void>.Continuation
    public nonisolated let arrivals: AsyncStream<Void>

    public init() {
        (arrivals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func post<Value: FaceValue>(_ value: Value, at key: FaceKey) {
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

    public func read<Value: Sendable, Projection: FaceValue>(
        at key: FaceKey, _ load: @Sendable () async throws -> (Value, Projection)
    ) async rethrows -> Value {
        let latest = reads[key] ?? LatestRead()
        reads[key] = latest
        let (value, _) = try await latest.read(load, publish: { self.publish($0.1, at: key) })
        return value
    }

    private func publish<Value: FaceValue>(_ value: Value, at key: FaceKey) {
        publish { stage(AnyFaceValue(value), at: key, into: &$0) }
    }

    private func stage(_ value: AnyFaceValue, at key: FaceKey, into change: inout FaceBatch) {
        if let previous = retained.values[key], previous.same(as: value) { return }
        pending.values[key] = value
        pending.removals.remove(key)
        retained.values[key] = value
        change.values[key] = value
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
        guard retained.values.removeValue(forKey: key) != nil else { return }
        let wasEmpty = pending.isEmpty
        pending.values.removeValue(forKey: key)
        pending.removals.insert(key)
        var change = FaceBatch()
        change.removals.insert(key)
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
        guard var sink = sinks[epoch] else {
            throw WireFailure(code: "frame_receipt_epoch", message: "The applied frame's connection is not attached.",
                              cause: "Epoch \(epoch); sequence \(sequence)", effects: .none)
        }
        guard sequence > sink.appliedSequence, sequence < sink.sequence else {
            throw WireFailure(code: "frame_receipt_sequence", message: "The applied frame is not a new delivered sequence.",
                cause: "Epoch \(epoch); received \(sequence), applied \(sink.appliedSequence), next \(sink.sequence)", effects: .none)
        }
        guard Set(ids).count == ids.count, ids.allSatisfy({ id in
            guard let barrier = remoteBarriers[id] else { return false }
            return barrier.epoch == epoch && barrier.sequence <= sequence
        }) else {
            throw WireFailure(code: "frame_receipt_barriers", message: "The applied frame contains duplicate or unheld barriers.",
                cause: "Epoch \(epoch); sequence \(sequence); barriers " + ids.map(\.uuidString).joined(separator: ","), effects: .none)
        }
        sink.appliedSequence = sequence
        sinks[epoch] = sink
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
    private let selections = NSMapTable<NSString, AnyObject>.weakToWeakObjects()

    fileprivate init() {}

    @discardableResult fileprivate func apply(_ next: AnyFaceValue) -> Bool {
        if let value, value.same(as: next) { return false }
        current = next
        value = next
        refreshSelections(next)
        return true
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

    public func select<Value: FaceValue, Part: Equatable>(_ name: String, as type: Value.Type,
                                                          _ part: @escaping (Value?) -> Part) -> Part {
        self[selection(name, as: type, part)].part
    }

    public func selection<Value: FaceValue, Part: Equatable>(_ name: String, as type: Value.Type,
                                                             _ part: @escaping (Value?) -> Part) -> FaceSelection<Value, Part> {
        let key = name as NSString
        if let selection = selections.object(forKey: key) as? FaceSelection<Value, Part> { return selection }
        let selection = FaceSelection(name: key, part, from: current)
        selections.setObject(selection, forKey: selection.name)
        return selection
    }

    public func value<Value: FaceValue>(as type: Value.Type) -> Value? { value?.base as? Value }
}

@MainActor
private protocol FaceSelectionBox: AnyObject {
    func refresh(_ value: AnyFaceValue?)
}

@MainActor @Observable
public final class FaceSelection<Value: FaceValue, Part: Equatable>: NSObject, FaceSelectionBox {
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
        if let slot = slots[key] { return slot }
        let slot = FaceSlot()
        slots[key] = slot
        return slot
    }

    private func apply(_ batch: FaceBatch) {
        var gone = batch.removals
        if batch.replacesAll { gone.formUnion(slots.keys) }
        gone.subtract(batch.values.keys)
        if batch.replacesAll { for slot in slots.values { slot.clear() } }
        for key in batch.removals { slots[key]?.clear() }
        for (key, value) in batch.values {
            slot(key).apply(value)
        }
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
                if let previous = pending, previous.approvals != counts.approvals
                    || previous.statuses.toastQueues != counts.statuses.toastQueues
                    || previous.inbox.asking != counts.inbox.asking || previous.inbox.rows != counts.inbox.rows {
                    flushCounts()
                }
                pending = counts
                for (key, other) in batch.values where key != .counts { slot(key).apply(other) }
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
        for slot in slots.values { slot.clear() }
        remoteEpoch = nil
        remoteSequence = 0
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

    private static func supersedes(_ previous: any FaceValue, with next: any FaceValue) -> Bool {
        if let prior = previous as? TurnFace, let next = next as? TurnFace { return next.supersedesPreview(of: prior) }
        guard var partial = previous as? VoiceFace, let next = next as? VoiceFace,
              partial.phase == .listening, partial.state == .ready else { return false }
        partial.text = next.text
        return partial == next
    }
}

private struct FaceFeedSinkState {
    let continuation: AsyncThrowingStream<PendingFaceFrame, Error>.Continuation
    var tail: PendingFaceFrame?
    var sequence: UInt64 = 1
    var appliedSequence: UInt64 = 0
}

private struct FaceRemoteBarrier {
    let epoch: UUID
    let sequence: UInt64
    var continuation: CheckedContinuation<Void, Error>?
}
