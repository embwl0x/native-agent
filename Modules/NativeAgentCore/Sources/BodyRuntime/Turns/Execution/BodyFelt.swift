import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization

// Blueprint: | `BodyFelt.swift` | `BodyFelt`: the one body line a turn carries for deviations the agent's turns have not been told and told faults a real pass cleared, and its said-memory |

enum BodyFelt {
    struct Pending: Sendable, Equatable {
        let line: String
        let organs: [String]
        let recovered: [String: OrganBody.Mark]
        let said: [String: OrganBody.Mark]?
        let observation: Observation?
    }

    final class Observation: Sendable, Equatable {
        let dataRoot: URL
        let tickets: [String: LatestRead.Ticket]

        init(dataRoot: URL, organs: [String]) {
            self.dataRoot = dataRoot
            tickets = publication.withLock { published in
                var reads = published[dataRoot] ?? [:]
                let tickets = Dictionary(uniqueKeysWithValues: organs.map { organ in
                    let read = reads[organ] ?? LatestRead()
                    reads[organ] = read
                    return (organ, read.begin())
                })
                published[dataRoot] = reads
                return tickets
            }
        }

        deinit {
            publication.withLock { published in
                for (organ, ticket) in tickets { published[dataRoot]?[organ]?.retire(ticket) }
            }
        }

        static func == (lhs: Observation, rhs: Observation) -> Bool { lhs === rhs }
    }

    private static func said(_ dataRoot: URL) -> Kept<[String: OrganBody.Mark]> {
        .at(dataRoot.appendingPathComponent("mind/body_said.json"), empty: [:], form: .json([.sortedKeys], iso8601: true))
    }

    static func pending(dataRoot: URL, now: Date) async -> Pending? {
        let done = ScopedWaiter()
        let previous = readTails.withLock { $0.updateValue(done, forKey: dataRoot) }
        if let previous { await Task { await previous.park() }.value }
        defer {
            readTails.withLock { if $0[dataRoot] === done { $0.removeValue(forKey: dataRoot) } }
            done.resume()
        }
        guard !Task.isCancelled else { return nil }
        let read: OrganBody?
        do { read = try await OrganBody.read(now: now) }
        catch {
            return Pending(line: "In my body: I can't read my organ beats (\(error.localizedDescription)); mind.body names what is known.",
                           organs: [], recovered: [:], said: nil, observation: nil)
        }
        guard let body = read else { return nil }
        let said: [String: OrganBody.Mark]
        do { said = try Self.said(dataRoot).read() }
        catch {
            nativeLog("body: what was already said about it could not be read: %@", error.localizedDescription)
            let told = Array(body.felt.prefix(OrganBody.feltLineLimit))
            let organs = told.map(\.organ)
            let fresh = OrganBody.feltLine(told, now: now).map { " " + $0 } ?? ""
            return Pending(line: "I can't tell what I've already said about my body." + fresh,
                           organs: organs, recovered: [:], said: body.marks(feeling: told, over: [:]),
                           observation: Observation(dataRoot: dataRoot, organs: organs))
        }
        let unfelt = body.unfelt(said)
        let told = Array(unfelt.prefix(OrganBody.feltLineLimit))
        let back = Array(body.recovered(said).prefix(OrganBody.feltLineLimit - told.count))
        guard let line = OrganBody.feltLine(unfelt, recovered: back, now: now) else { return nil }
        let organs = told.map(\.organ)
        let recovered = Dictionary(uniqueKeysWithValues: back.compactMap { line in said[line.organ].map { (line.organ, $0) } })
        return Pending(line: line, organs: organs, recovered: recovered, said: body.marks(feeling: told, over: said),
                       observation: Observation(dataRoot: dataRoot, organs: organs + back.map(\.organ)))
    }

    static func markSaid(_ pending: Pending) {
        guard let said = pending.said, let observation = pending.observation else { return }
        let dataRoot = observation.dataRoot
        do {
            try publication.withLock { published in
                guard let reads = published[dataRoot] else { return }
                let accepted = observation.tickets.filter { reads[$0.key]?.canPublish($0.value) == true }
                guard !accepted.isEmpty || observation.tickets.isEmpty else { return }
                try Self.said(dataRoot).edit(.startOver) { merged in
                    for organ in accepted.keys {
                        if let recovered = pending.recovered[organ] {
                            if merged[organ] == recovered { merged.removeValue(forKey: organ) }
                        } else {
                            merged[organ] = said[organ]
                        }
                    }
                }
                for (organ, ticket) in accepted { reads[organ]?.publish(ticket) {} }
            }
        } catch {
            nativeLog("body: what this turn said about it could not be saved, so it is said again: %@", error.localizedDescription)
        }
    }

    private static let publication = Mutex<[URL: [String: LatestRead]]>([:])
    private static let readTails = Mutex<[URL: ScopedWaiter]>([:])
}
