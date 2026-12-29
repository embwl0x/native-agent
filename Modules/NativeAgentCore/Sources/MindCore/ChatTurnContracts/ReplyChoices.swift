import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MacNerves
import Synchronization
// Blueprint: | `ReplyChoices.swift` | The things a turn shows with its reply, in the order shown across its nested calls: each once, two versions or two pieces with the same bytes staying two, with how much of the reply was written before it and its shape, measured then; the reply being written is told the whole list of what stands each time it changes, one change after another |

public final class ReplyChoices: Sendable {
    private struct Standing {
        var things: [TurnCheckpoint.ReplyChoice] = []
        var written = 0
        var told: [TurnCheckpoint.ReplyChoice] = []
        var telling: Task<Void, Never>?

        func eligible(_ restricted: Bool) -> [TurnCheckpoint.ReplyChoice] { things.filter { !restricted || $0.fromTurnImage } }
    }

    private let standing = Mutex(Standing())
    private let tell: @Sendable ([TurnCheckpoint.ReplyChoice]) async -> Void

    package init(tell: @escaping @Sendable ([TurnCheckpoint.ReplyChoice]) async -> Void) { self.tell = tell }

    package func wrote(_ words: String) {
        let written = TranscriptPlace.written(words)
        standing.withLock { $0.written = written }
    }

    @discardableResult
    @concurrent package func choose(_ path: String, made: TurnCheckpoint.ReplyChoice.Made? = nil, fromTurnImage: Bool = false) async
        -> (path: String, isNew: Bool) {
        let same = standing.withLock { $0.things }.first { held in
            if FileSystemActions.Original.sheetID(path) != FileSystemActions.Original.sheetID(held.path) { return false }
            return (held.made == nil || made == nil || held.made == made) && FileManager.default.contentsEqual(atPath: held.path, andPath: path)
        }
        let kept = same?.path ?? path
        let shape = await Sight.shape(of: URL(fileURLWithPath: kept))
        return standing.withLock { held in
            (kept, Self.add(.init(path: kept, fromTurnImage: fromTurnImage, wordsBefore: held.written, shape: shape, made: made), to: &held.things))
        }
    }

    package func restore(_ choice: TurnCheckpoint.ReplyChoice) {
        standing.withLock { _ = Self.add(choice, to: &$0.things) }
    }

    package func withdraw(for turn: Turn) async {
        standing.withLock { $0.things.removeAll() }
        await show(for: turn)
    }

    private static func add(_ choice: TurnCheckpoint.ReplyChoice, to things: inout [TurnCheckpoint.ReplyChoice]) -> Bool {
        guard let index = things.firstIndex(where: { $0.path == choice.path }) else {
            things.append(choice)
            return true
        }
        if choice.fromTurnImage { things[index].fromTurnImage = true }
        if things[index].made == nil, choice.made != nil { (things[index].made, things[index].shape) = (choice.made, choice.shape) }
        return false
    }

    package func show(for turn: Turn) async {
        let restricted = turn.untrustedSteering
        let telling = standing.withLock { [tell] held in
            let now = held.eligible(restricted)
            if now != held.told {
                held.told = now
                held.telling = Task { [before = held.telling] in
                    await before?.value
                    await tell(now)
                }
            }
            return held.telling
        }
        await telling?.value
    }

    package func selections(for turn: Turn) -> [TurnCheckpoint.ReplyChoice] {
        let restricted = turn.untrustedSteering
        return standing.withLock { $0.eligible(restricted) }
    }
}
