import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `TalkTimings.swift` | Elapsed times of recent talk exchanges on this iPhone's own clock, by exchange identity, with no words or audio, each told to the Mac once nothing more of it can be timed |

@MainActor
@Observable
final class TalkTimings {
    static let shared = TalkTimings()

    struct Entry: Identifiable {
        let id: String
        var at = Date()
        var quiet: Bool
        var exchange: SpokenExchange
        var isSettled = false

        var line: String {
            let measured = exchange.parts.compactMap { name, elapsed in
                elapsed.map { "\(name) \($0.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)))" }
            }
            let line = ((quiet ? ["captions only"] : []) + measured).joined(separator: " · ")
            return line.isEmpty ? "Sent" : line
        }

        var talk: ZoneDevice.Talk {
            .init(message: id, at: at, quiet: quiet, ms: exchange.milliseconds)
        }
    }

    private(set) var entries: [Entry] = []

    var settled: [ZoneDevice.Talk] { entries.filter(\.isSettled).map(\.talk) }

    func settle() {
        if let index = entries.indices.last { entries[index].isSettled = true }
    }

    func began(_ id: String, quiet: Bool, exchange: SpokenExchange) {
        settle()
        var exchange = exchange
        exchange.sent = .now
        entries.append(Entry(id: id, quiet: quiet, exchange: exchange))
        if entries.count > 20 { entries.removeFirst() }
    }

    func reply(_ id: String, text: String, after position: SpokenPosition?) {
        guard let entry = entries.last, entry.id == id, !entry.isSettled, entry.exchange.reply == nil,
              text.contains(where: { !$0.isWhitespace }) else { return }
        let now = ContinuousClock.now
        if let position, position.count > 0 {
            let words = SpokenReading(text).phrases
            guard words.count > position.count, position.matches(words) else { return }
        }
        mark(id, \.reply, at: now)
    }

    func mark(_ id: String, _ step: WritableKeyPath<SpokenExchange, ContinuousClock.Instant?>, at time: ContinuousClock.Instant = .now) {
        guard let index = entries.indices.last, entries[index].id == id, !entries[index].isSettled,
              entries[index].exchange[keyPath: step] == nil else { return }
        entries[index].exchange[keyPath: step] = time
        if entries[index].exchange.sound != nil { entries[index].isSettled = true }
    }
}
