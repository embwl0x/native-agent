import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `DeskHeld.swift` | `DeskHeld`, `DeskStore.now`: one folded Desk per data root in memory; a write takes it out and puts back what it saved with the journal's stamp then, so a reader sees committed work or waits for it and the Doctor reads the journal again only when something else changed it |

final class DeskHeld: Sendable {
    struct Value: Sendable {
        let feed: DeskFeed
        let now: DeskState
        let journal: SnapshotTailOpLog.FileStamp?
        let place: UInt64
        var circulation: DeskCirculation?
    }

    private struct State {
        var value: Value?
        var place: UInt64 = 0
    }

    private static let places = Mutex<[String: DeskHeld]>([:])
    private let state = Mutex(State())

    static func at(_ journal: URL) -> DeskHeld {
        let spelled = journal.path
        return places.withLock { places in
            if let held = places[spelled] { return held }
            let resolved = journal.resolvingSymlinksInPath().path
            let held = places[resolved] ?? DeskHeld()
            places[resolved] = held
            places[spelled] = held
            return held
        }
    }

    var value: Value? { state.withLock { $0.value } }

    @discardableResult
    func put(_ feed: DeskFeed, now: DeskState, journal: SnapshotTailOpLog.FileStamp?) -> Value {
        state.withLock { state in
            state.place += 1
            let value = Value(feed: feed, now: now, journal: journal, place: state.place)
            state.value = value
            return value
        }
    }

    func takeOut() {
        state.withLock { $0.value = nil }
    }

    func circulation(at date: Date) -> DeskCirculation? {
        guard let held = value else { return nil }
        if let circulation = held.circulation, circulation.planValid(at: date) { return circulation }
        let built = DeskCirculation.build(state: held.now, now: date, timeZoneID: TimeZone.current.identifier)
        state.withLock { state in
            guard state.value?.place == held.place else { return }
            state.value?.circulation = built
        }
        return built
    }
}

extension DeskStore {
    public var now: DeskState {
        get async throws {
            if let value = held.value { return value.now }
            return try await DurableFiles.withFileLock(opsPath) { try await readHeldUnlocked().now }
        }
    }

    public func liveState() async throws -> DeskState { try await now }

    package func readCirculation(at date: Date) async throws -> DeskCirculation {
        let state = try await now
        return held.circulation(at: date)
            ?? DeskCirculation.build(state: state, now: date, timeZoneID: TimeZone.current.identifier)
    }

    @discardableResult
    func holdFolded(_ feed: DeskFeed, life: String, journal: SnapshotTailOpLog.FileStamp?) -> DeskHeld.Value {
        held.put(feed, now: inCurrentLife(feed.state, life: life), journal: journal)
    }

    func readHeldUnlocked() async throws -> DeskHeld.Value {
        if let value = held.value { return value }
        let life = try DataRootLife.current(in: dataRoot)
        let journal = SnapshotTailOpLog.fileStamp(opsPath)
        let (ops, integrity) = try await readOpsUnlocked()
        return try holdFolded(Self.feed(base: readBaseUnlocked(), ops: ops, integrity: integrity), life: life, journal: journal)
    }

    func readFeedUnlocked() async throws -> DeskFeed { try await readHeldUnlocked().feed }
}
