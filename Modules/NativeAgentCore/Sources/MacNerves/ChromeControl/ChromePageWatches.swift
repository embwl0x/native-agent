import Foundation
import PersistenceCore
import Synchronization
import SenseCore
import NativeAgentShared
// Blueprint: | `ChromePageWatches.swift` | Live page subscriptions across accepted workers, fenced by browser, group, tab and user sequence, with each readback matched once per subscription |

package final class ChromePageWatches: Sendable {
    package typealias Receipt = (document: String, mark: ActConsequences.Mark)

    private struct Watch: Sendable {
        let tabID: Int64
        let sequence: JSONValue
        let group: Int64?
        let host: String
        let continuation: AsyncThrowingStream<JSONValue, Error>.Continuation
        var view: [String: JSONValue] = [:]
        var restoring = false
        var latest: JSONValue?
        var arrival: Receipt?
        var readback: Receipt?
        var acting: ScopedWaiter?

        mutating func retire(except document: String? = nil) {
            if arrival?.document != document { arrival = nil }
            if readback?.document != document { readback = nil }
        }

        mutating func consume(arrival observed: () -> ActConsequences.Change?, readback content: () -> ActConsequences.Change?) -> Bool {
            var matched = false
            if let arrival, let change = observed(), arrival.mark.recognizes(change) {
                self.arrival = nil
                matched = true
            }
            if let readback, let change = content(), readback.mark.recognizes(change) {
                self.readback = nil
                matched = true
            }
            return matched
        }
    }
    private struct State {
        var channel: UUID?
        var watches: [UUID: Watch] = [:]
    }
    private let state = Mutex(State())

    func subscribe(id: UUID, channel: UUID, tab: ChromeConversationTab, host: String, snapshot: JSONValue?) throws
        -> AsyncThrowingStream<JSONValue, Error> {
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        try state.withLock { state in
            guard state.channel == channel else { throw ChromeControlRuntimeError.disconnected }
            var watch = Watch(tabID: tab.tabID, sequence: tab.userSequence, group: tab.groupID, host: host.lowercased(),
                continuation: pair.continuation)
            if let snapshot {
                watch.view = Self.view(snapshot)
                watch.latest = snapshot.objectValue?["snapshotId"]
                watch.continuation.yield(snapshot)
            }
            state.watches[id] = watch
        }
        pair.continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.watches[id] = nil }
        }
        return pair.stream
    }

    private static func view(_ value: JSONValue) -> [String: JSONValue] {
        value.objectValue?["reading"]?.objectValue?.filter { ["scope", "maxNodes", "maxTextChars"].contains($0.key) } ?? [:]
    }

    func attach(channel: UUID, tabs: [Int64: ChromeConversationTab], sameBrowser: Bool) -> [JSONValue] {
        var ended: [Watch] = []
        var pages: [Int64: JSONValue] = [:]
        state.withLock { state in
            state.channel = channel
            for (id, watch) in state.watches {
                guard sameBrowser, let tab = tabs[watch.tabID], tab.userSequence == watch.sequence,
                      let group = watch.group, group >= 0, tab.groupID == group,
                      watch.host == "*" || tab.url.flatMap({ URL(string: $0)?.host?.lowercased() }) == watch.host else {
                    ended.append(watch)
                    state.watches[id] = nil
                    continue
                }
                state.watches[id]?.restoring = true
                state.watches[id]?.latest = nil
                pages[watch.tabID] = .object(["tabId": .int(watch.tabID), "userSequence": watch.sequence, "view": .object(watch.view)])
            }
        }
        for watch in ended {
            watch.continuation.finish(throwing: ChromeControlRuntimeError.conversationContext("I can no longer verify the same owned Chrome tab."))
        }
        return Array(pages.values)
    }

    func changed(channel: UUID, tabID: Int64, host: String, snapshot: JSONValue) {
        var moved: [Watch] = []
        state.withLock { state in
            guard state.channel == channel else { return }
            for (id, watch) in state.watches where watch.tabID == tabID {
                guard watch.host == "*" || watch.host == host else {
                    moved.append(watch)
                    state.watches[id] = nil
                    continue
                }
                if let document = snapshot.objectValue?["documentId"]?.nonemptyString {
                    state.watches[id]?.retire(except: document)
                }
                state.watches[id]?.latest = snapshot.objectValue?["snapshotId"]
                state.watches[id]?.view = Self.view(snapshot)
                watch.continuation.yield(snapshot)
            }
        }
        for watch in moved {
            watch.continuation.finish(throwing: ChromeControlRuntimeError.conversationContext("The Chrome page moved to another site."))
        }
    }

    func invalidated(channel: UUID, tabID: Int64) {
        state.withLock { state in
            guard state.channel == channel else { return }
            for (id, watch) in state.watches where watch.tabID == tabID { state.watches[id]?.retire() }
        }
    }

    package func acting(on tab: Int64) -> ScopedWaiter? {
        state.withLock { state in
            guard state.watches.values.contains(where: { $0.tabID == tab }) else { return nil }
            let done = ScopedWaiter()
            for (id, watch) in state.watches where watch.tabID == tab {
                state.watches[id]?.retire()
                state.watches[id]?.acting = done
            }
            return done
        }
    }

    package func marked(tab: Int64, arrival: Receipt? = nil, readback: Receipt? = nil, only: UUID? = nil) {
        state.withLock { state in
            for (id, watch) in state.watches where watch.tabID == tab && (only == nil || only == id) {
                state.watches[id]?.retire(except: arrival?.document ?? readback?.document)
                if let arrival { state.watches[id]?.arrival = arrival }
                if let readback { state.watches[id]?.readback = readback }
            }
        }
    }

    package func awaitReceipt(id: UUID) async {
        while let acting = state.withLock({ $0.watches[id]?.acting }), !Task.isCancelled {
            await acting.park()
            state.withLock { state in
                if state.watches[id]?.acting === acting { state.watches[id]?.acting = nil }
            }
        }
    }

    package func consequence(id: UUID, arrival: @autoclosure () -> ActConsequences.Change?,
                             readback: @autoclosure () -> ActConsequences.Change?) -> Bool {
        state.withLock { state in
            state.watches[id]?.consume(arrival: arrival, readback: readback) == true
        }
    }

    package func read(id: UUID, snapshot: JSONValue, moved: Bool, arrival: @autoclosure () -> ActConsequences.Change?,
                      readback: @autoclosure () -> ActConsequences.Change?) -> Bool {
        state.withLock { state in
            guard state.watches[id]?.restoring == false else { return false }
            let own = state.watches[id]?.consume(arrival: arrival, readback: readback) == true
            guard !moved || own else { return false }
            state.watches[id]?.view = Self.view(snapshot)
            state.watches[id]?.latest = snapshot.objectValue?["snapshotId"]
            return true
        }
    }

    package func isLatest(id: UUID, snapshot: JSONValue) -> Bool {
        state.withLock { state in
            guard let latest = state.watches[id]?.latest else { return false }
            return latest == snapshot.objectValue?["snapshotId"]
        }
    }

    package func received(id: UUID, snapshot: JSONValue) {
        state.withLock { state in
            if let latest = state.watches[id]?.latest, latest == snapshot.objectValue?["snapshotId"] {
                state.watches[id]?.restoring = false
            }
        }
    }

    func end(channel: UUID? = nil, tabID: Int64? = nil, error: Error) {
        var ended: [Watch] = []
        state.withLock { state in
            guard channel == nil || state.channel == channel else { return }
            if tabID == nil { state.channel = nil }
            for (id, watch) in state.watches where tabID == nil || watch.tabID == tabID {
                ended.append(watch)
                state.watches[id] = nil
            }
        }
        for watch in ended { watch.continuation.finish(throwing: error) }
    }
}
