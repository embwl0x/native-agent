import Foundation
// Blueprint: | `ChatStreamPacer.swift` | How much of a growing answer stands: at the Mac's word rate, or, where words come some at a time (`TranscriptArrival`), what has come spread evenly until the next is due |

@MainActor
public final class ChatStreamPacer {
    static let wordsPerSecond = 80.0
    nonisolated public static let maxLagBytes = 600
    static let bufferBytes = 50
    static let maxWordBytes = 12
    static let hiddenGap = 0.25

    private(set) var shown = -1
    private var budget = 0.0
    private var lastTick: TimeInterval?
    private var waitingAtLastTick = false
    private var spread = Spread()

    private struct Spread {
        var target = 0
        var from = 0
        var since: TimeInterval = 0
        var lasts: TimeInterval = 1
    }

    public init() {}

    init(shown: Int) { self.shown = shown }

    static func multiplier(backlog: Int) -> Double {
        let buffered = Double(backlog)
        if buffered < 37.5 { return 0.9 }
        if buffered <= 75 { return 1 }
        return min(2, 1 + 0.75 * (buffered - 75) / 75)
    }

    public func advance(_ text: String, now: TimeInterval, maxLagBytes: Int) -> Int {
        let utf8 = text.utf8
        let target = utf8.count
        let gap = max(0, now - (lastTick ?? now))
        lastTick = now
        guard shown >= 0, shown <= target, !(waitingAtLastTick && gap > Self.hiddenGap) else {
            shown = target
            budget = 0
            waitingAtLastTick = false
            return shown
        }
        if target - shown > maxLagBytes {
            shown = Self.boundary(utf8, atOrAfter: target - Self.bufferBytes, limit: target)
        }
        let backlog = target - shown
        if backlog > 0 {
            let multiplier = Self.multiplier(backlog: backlog)
            budget = min(budget + Self.wordsPerSecond * multiplier * gap, multiplier > 1 ? 2 : 1)
            while budget >= 1, shown < target {
                shown = Self.wordEnd(utf8, from: shown, limit: target)
                budget -= 1
            }
        } else {
            budget = 0
        }
        if gap > 0 { waitingAtLastTick = shown < target }
        return shown
    }

    func advance(_ text: String, now: TimeInterval, maxLagBytes: Int, arrival: TranscriptArrival) -> Int {
        let utf8 = text.utf8
        let target = utf8.count
        guard shown >= 0 else {
            shown = target
            spread = Spread(target: target, from: target, since: now, lasts: arrival.due.lowerBound)
            return shown
        }
        shown = min(shown, target)
        if target != spread.target {
            if target - shown > maxLagBytes {
                shown = Self.boundary(utf8, atOrAfter: target - Self.bufferBytes, limit: target)
            }
            let due = arrival.due
            let gap = spread.target == 0 ? due.lowerBound : min(max(now - spread.since, due.lowerBound), due.upperBound)
            spread = Spread(target: target, from: shown, since: now, lasts: gap)
        }
        let part = min(1, max(0, now - spread.since) / spread.lasts)
        let reach = min(target, max(spread.from + 1, spread.from + Int((Double(target - spread.from) * part).rounded(.up))))
        while shown < reach { shown = Self.wordEnd(utf8, from: shown, limit: target) }
        return shown
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0D
    }

    static func wordEnd(_ utf8: String.UTF8View, from: Int, limit: Int) -> Int {
        var offset = from
        var index = utf8.index(utf8.startIndex, offsetBy: from)
        while offset < limit, isSpace(utf8[index]) {
            offset += 1
            index = utf8.index(after: index)
        }
        let wordStart = offset
        while offset < limit, !isSpace(utf8[index]) {
            if offset - wordStart >= maxWordBytes, !UTF8.isContinuation(utf8[index]) { break }
            offset += 1
            index = utf8.index(after: index)
        }
        return offset
    }

    static func boundary(_ utf8: String.UTF8View, atOrAfter offset: Int, limit: Int) -> Int {
        var offset = max(0, offset)
        var index = utf8.index(utf8.startIndex, offsetBy: offset)
        while offset < limit, !isSpace(utf8[index]) {
            offset += 1
            index = utf8.index(after: index)
        }
        return offset
    }
}
