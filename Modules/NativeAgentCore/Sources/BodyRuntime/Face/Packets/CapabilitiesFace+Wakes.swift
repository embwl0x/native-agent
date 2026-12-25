import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `CapabilitiesFace+Wakes.swift` | What wakes an ability or sense, read from the clock and its live watches: the next time, or that it is not watching, in a person's sentence; the reason stays in its document |

extension CapabilitiesFace {
    struct Wakes: Sendable {
        private var next: [String: Date] = [:]
        private(set) var unheld: [String: [(signal: String, words: String, since: Date?)]] = [:]
        private(set) var unread: String?

        nonisolated static func read(_ dataRoot: URL) async -> Wakes {
            var wakes = Wakes()
            do {
                let files = try AbilityStore(dataRoot: dataRoot).files(includeProposals: false)
                var held: [String: Set<String>] = [:]
                for time in try await OneClock.at(dataRoot).times(owner: "part") {
                    guard let part = time.payload?.objectValue?["part"]?.stringValue else { continue }
                    if let signal = time.payload?.objectValue?["signal"]?.stringValue { held[part, default: []].insert(signal) }
                    wakes.next[part] = min(wakes.next[part] ?? time.next, time.next)
                }
                for watch in await PartWakeCoordinator.shared.unattached() {
                    wakes.unheld[watch.id, default: []].append((watch.signal, "It is not watching \(watch.signal): \(watch.words)", watch.since))
                }
                for file in files {
                    for signal in file.wakes where signal.hasPrefix(Parts.schedulePrefix) && held[file.id]?.contains(signal) != true {
                        let why: String
                        do { _ = try Parts.nextWake(signal); why = "The clock does not hold \(signal), so nothing wakes it then." }
                        catch { why = error.localizedDescription }
                        wakes.unheld[file.id, default: []].append((signal, why, nil))
                    }
                }
            } catch { wakes.unread = error.localizedDescription }
            return wakes
        }

        func missing(_ id: String) -> Bool { unheld[id] != nil }

        func sentence(_ id: String, declares: Bool) -> String? {
            if let watch = unheld[id]?.first {
                guard watch.signal.hasPrefix("file.changed:") else {
                    return next[id].map { "One of its times isn't on the clock. It next wakes \(Parts.wakeWords($0))." }
                        ?? "It has no time that works, so it won't wake by itself."
                }
                return "It isn't watching \(URL(fileURLWithPath: String(watch.signal.dropFirst("file.changed:".count))).lastPathComponent), so nothing there wakes it."
            }
            if let at = next[id] { return "It next wakes \(Parts.wakeWords(at))." }
            return declares && unread != nil ? "I can't tell right now whether its watch is on." : nil
        }

        func document(_ id: String) -> String? {
            let lines = (unheld[id] ?? []).map { $0.words } + (next[id].map { ["Next " + Parts.wakeWords($0)] } ?? [])
                + (unread.map { ["Its watches could not be read: " + $0] } ?? [])
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }
}
