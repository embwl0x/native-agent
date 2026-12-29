import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore.swift` | `DeskStore`, `currentRevision`, `continuation`, `setContinuation` |
public struct DeskStore: Sendable {
    public struct CreateResult: Sendable, Equatable {
        public let item: DeskItem
        public let reusedEquivalent: Bool
        package let noteOp: DeskOp?
        package let move: DeskNextMove
        package let changed: Bool

        init(_ handle: String, reusedEquivalent: Bool, state: DeskState, root: URL, committed: [DeskOp] = []) throws {
            guard let item = state.items.first(where: { $0.handle == handle }) else { throw DeskError.unknownHandle(handle) }
            move = state.move(for: item, dataRoot: root)
            changed = !committed.isEmpty
            self.item = item
            self.reusedEquivalent = reusedEquivalent
            noteOp = committed.first { $0.body.token == "append_note" }
        }
    }
    public static let logLabel = "DeskStore"
    static let truthRevision = Mutex<UInt64>(0)
    public static var currentRevision: UInt64 { truthRevision.withLock { $0 } }
    public let dataRoot: URL
    let changeBus: StoreChangeBus
    let held: DeskHeld
    let opsCompactionThreshold = 2_048
    public init(
        dataRoot: URL,
        changeBus: StoreChangeBus = .shared
    ) {
        self.dataRoot = dataRoot
        self.changeBus = changeBus
        held = DeskHeld.at(dataRoot.appendingPathComponent(Self.opsRelativePath))
    }
    var deskDir: URL { dataRoot.appendingPathComponent("desk", isDirectory: true) }
    static let opsRelativePath = "desk/desk_ops.jsonl"
    static let baseRelativePath = "desk/desk_ops_base.json"
    public var opsPath: URL { dataRoot.appendingPathComponent(Self.opsRelativePath) }
    public var basePath: URL { dataRoot.appendingPathComponent(Self.baseRelativePath) }
    public var archivePath: URL { deskDir.appendingPathComponent("desk_archive.jsonl") }
    public func continuation(_ handle: String) async throws -> DeskContinuation? {
        try await now.items.first { $0.handle == handle }?.continuation
    }
    public func setContinuation(_ handle: String, expectedRevision: String?, record: DeskContinuation,
                                requiresActive: Bool = false) async throws {
        guard DeskContinuation.fromJSON(record.toJSON()) != nil else { throw DeskContinuationError.unsafe }
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }),
                  item.continuation?.revision == expectedRevision else { throw DeskContinuationError.conflict }
            guard !item.status.isTerminal || item.continuation != nil else {
                throw DeskContinuationError.conflict
            }
            if requiresActive {
                guard item.status != .blocked, !item.requiresOwnerInput,
                      DeskSequencing.compute(state).byHandle[item.handle]?.isReady == true else {
                    throw DeskContinuationError.parked
                }
            }
            var ops: [DeskOp] = []
            if record.state == .blocked, !item.status.isTerminal,
               item.status != .blocked || !item.requiresOwnerInput {
                let ask = DeskOp(handle: handle,
                    body: .setStatus(status: .blocked,
                        blockedReason: """
                            Work on this stopped partway. Check what it left unfinished, then set this task back to todo to continue, \
                            or cancel it.
                            """,
                        waitingOn: "owner", progress: nil, assignee: nil, laneOf: nil))
                try Self.validateHierarchyTransition(ask, in: state)
                try Self.validatePursuitInvariants(ask, in: state, viaGenericPath: true)
                ops.append(ask)
            }
            ops.append(DeskOp(handle: handle, body: .setContinuation(record: record)))
            try await commitUnlocked(ops, feed: feed)
        }
    }
    package static func isNumber(_ alias: String) -> Bool {
        alias.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { Int($0).map { $0 > 0 && $0 < Int.max } == true }
    }
    static func nextAlias(parentHandle: String?, parentAlias: String?, in reduction: Reduction) throws -> String {
        let highWater = reduction.aliasHighWater[parentHandle ?? ""] ?? 0
        func advance(_ sequence: Int) throws -> Int {
            let next = sequence.addingReportingOverflow(1)
            guard sequence >= 0, !next.overflow, next.partialValue < Int.max else {
                throw NSError(domain: "Desk", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Desk alias sequence exhausted; saved feed preserved."])
            }
            return next.partialValue
        }
        let sequence = try advance(highWater)
        return parentAlias.map { "\($0).\(sequence)" } ?? "\(sequence)"
    }
}
