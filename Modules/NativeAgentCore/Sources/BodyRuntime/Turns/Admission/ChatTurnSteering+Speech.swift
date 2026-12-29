import Foundation
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `ChatTurnSteering+Speech.swift` | One speaker entering another conversation at a time, through the saving of its words. A turn waiting on the speaker hears it in place |

extension ChatTurnSteering {
    struct Speech: NativeAgentCore.TurnPart, Sendable {
        static let unset: Speech? = nil
        let session: String
        private let id = UUID()
        private let root: String
        private let source: String?

        init(into session: String, from turn: Turn) {
            self.init(into: session, source: turn.session, dataRoot: turn.dataRoot)
        }

        init(into session: String, source: String?, dataRoot: URL) {
            self.session = session
            root = ChatTurnSteering.rootKey(dataRoot)
            self.source = source
        }

        private struct InFlight {
            var change: ScopedWaiter?
            var speakers: [String: UUID] = [:]
            var waits: [UUID: (from: String, on: Set<String>)] = [:]

            func depends(_ session: String, on source: String?) -> Bool {
                guard let source else { return false }
                var visiting = [session], seen: Set<String> = []
                while let next = visiting.popLast() {
                    if next == source { return true }
                    if seen.insert(next).inserted {
                        for wait in waits.values where wait.from == next { visiting += wait.on }
                    }
                }
                return false
            }
        }

        private static let flights = Mutex<[String: InFlight]>([:])

        static func changed(_ root: String) {
            let change = flights.withLock { all in
                defer { all[root]?.change = nil }
                return all[root]?.change
            }
            change?.resume()
        }

        static func waiting(_ session: String, on jobs: Set<String>, id: UUID, root: URL) {
            let key = ChatTurnSteering.rootKey(root)
            flights.withLock { $0[key, default: InFlight()].waits[id] = (session, jobs) }
            changed(key)
        }

        static func finishedWaiting(_ id: UUID, root: URL) {
            let key = ChatTurnSteering.rootKey(root)
            flights.withLock { $0[key]?.waits[id] = nil }
        }

        func enter(stoppingAt flag: URL? = nil) async throws {
            defer { Self.flights.withLock { $0[root]?.waits[id] = nil } }
            while true {
                try Task.checkCancellation()
                let change = Self.flights.withLock { all -> ScopedWaiter? in
                    var flight = all[root] ?? InFlight()
                    defer { all[root] = flight }
                    if flight.speakers[session] == id { return nil }
                    let busy = ChatTurnSteering.answering(in: session, root: root)
                    if flight.speakers[session] == nil && (!busy || flight.depends(session, on: source)) {
                        flight.speakers[session] = id
                        return nil
                    }
                    if let source { flight.waits[id] = (source, [session]) }
                    if flight.change == nil { flight.change = ScopedWaiter() }
                    return flight.change
                }
                guard let change else { return }
                try await TurnEngine.untilStopped(flag) { await change.park() }
            }
        }

        func leave() {
            let moved = Self.flights.withLock { all -> Bool in
                guard all[root]?.speakers[session] == id else { return false }
                all[root]?.speakers[session] = nil
                return true
            }
            if moved { Self.changed(root) }
        }
    }
}
