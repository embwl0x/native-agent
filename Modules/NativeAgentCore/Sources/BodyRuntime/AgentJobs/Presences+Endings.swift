import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Presences+Endings.swift` | Session changes reach their watched reads and endings reach Attention while the user or a piece of work is counting on something |

extension Presences {
    static let endingDoor = "agents:session"

    static func endingKey(_ here: Presence, at since: Date) -> String {
        "session:" + here.session + ":" + NativeTimestampFormat.fractionalZulu(since)
    }

    static func tellEndings(from before: [Presence], to now: [Presence], dataRoot: URL) {
        let stood = Dictionary(before.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        let here = Set(now.map(\.address))
        let changed = now.filter { now in stood[now.address].map { $0 != now } == true } + before.filter { !here.contains($0.address) }
        if !changed.isEmpty {
            Task {
                for here in changed {
                    await PartWakeCoordinator.shared.changed("session.changed:" + here.session, agent: here.agent, dataRoot: dataRoot)
                }
            }
        }
        let ended = now.compactMap { here -> (here: Presence, title: String, since: Date)? in
            guard let earlier = stood[here.address], let since = here.since,
                  earlier.since != since || earlier.ask != here.ask || earlier.exchange.reply != here.exchange.reply,
                  let words = TodayEndings.words(here),
                  here.standing != .closed || [.working, .waiting].contains(earlier.standing) else { return nil }
            return (here, words.title, since)
        }
        guard !ended.isEmpty else { return }
        Task(priority: .utility) {
            do {
                guard try await !NativeCognitionRuntime.countedByTheUser(dataRoot: dataRoot, at: Date()).isEmpty else { return }
                let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
                for (here, title, since) in ended where !here.commissioned(jobs) {
                    try await Attention.postChecked(Happening(.world, subject: "session:" + here.session, door: endingDoor, who: here.name, words: title,
                        content: [title, here.why, here.closing].compactMap(\.self).joined(separator: "\n"),
                        once: endingKey(here, at: since), peers: [here.agent]), dataRoot: dataRoot)
                }
            } catch { nativeLog("Presences: an ending was not told: %@", error.localizedDescription) }
        }
    }
}
