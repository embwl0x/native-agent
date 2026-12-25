import DeskCore
import Dispatch
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnEngine+FileStanding.swift` | How the files a round's calls name stand (`FileStanding`): a file action is held once for unsaved words in a window, another process still writing or a change since the agent last read it; for a read, a send and what a command names the fact stands beside the answer, and after a write whether the window shows the new text. Each fact is told once a turn; `act.standing` says how long the look took |

extension TurnEngine {
    func fileFacts(before calls: [ParsedToolCall], fresh: Set<Int>, told: [String], _ stem: TurnStem) async -> (at: [Int], facts: [String])? {
        let root = remPinsDataRoot ?? defaultDataRoot()
        let ahead = calls.map { ActThings.ahead(of: $0.name, input: $0.input, turn: stem.turn, dataRoot: root) }
        stem.owed.filesAhead = ahead
        let touched = ahead.reduce(into: Set<String>()) { $0.formUnion($1.changes); $0.formUnion($1.commands) }
        (stem.owed.filesStanding, stem.owed.filesAsRead) = ([], [])
        guard !touched.isEmpty else { return nil }
        let began = DispatchTime.now().uptimeNanoseconds
        let standing = await FileStanding.look(at: touched.sorted(), dataRoot: root, turn: stem.turn)
        let took = Int64((DispatchTime.now().uptimeNanoseconds &- began) / 1_000_000)
        stem.owed.filesStanding = standing
        if let session = stem.turn.session { stem.owed.filesAsRead = touched.filter { FilesRead.shared.isAsRead($0, in: session) } }
        stem.owed.fileFactsTold.formUnion(told)
        var held: [Int] = [], facts: [String] = []
        for at in calls.indices where fresh.contains(at) {
            let changes = ahead[at].changes
            var said = standing.filter { $0.isAbout(changes) }.flatMap { $0.windowFacts + [$0.writerFact].compactMap { $0 } }
            if let session = stem.turn.session { said += changes.sorted().compactMap { FilesRead.shared.changed($0, in: session) } }
            let new = said.filter { stem.owed.fileFactsTold.insert($0).inserted }
            guard !new.isEmpty else { continue }
            held.append(at)
            facts += new
        }
        TurnTraceBus.fireFromContext(kind: "act.standing", sessionId: stem.sessionId, surface: stem.surface, payload: .object([
            "files": .int(Int64(touched.count)), "standing": .int(Int64(standing.count)), "facts": .int(Int64(facts.count)), "ms": .int(took),
        ]), turn: stem.turn)
        return held.isEmpty ? nil : (held, facts)
    }

    func filesForDispatch(_ providerCalls: [ParsedToolCall], indices: [Int?], holds: [String?], root: URL, _ stem: TurnStem)
        -> ([ActThings.Ahead], [String], Turn) {
        let ahead = zip(providerCalls, indices).map { call, index -> ActThings.Ahead in
            guard stem.turn.doorPreview == nil else { return .init() }
            if let index, stem.owed.filesAhead.indices.contains(index) { return stem.owed.filesAhead[index] }
            return ActThings.ahead(of: call.name, input: call.input, turn: stem.turn, dataRoot: root)
        }
        var read = Set<String>(), commands = ActThings.Command.unset
        for (files, hold) in zip(ahead, holds) where hold == nil {
            read.formUnion(files.reads)
            commands.merge(files.shell) { first, _ in first }
        }
        var asking = stem.turn
        asking[ActThings.Command.self] = commands
        return (ahead, read.sorted(), asking)
    }

    func fileFacts(after calls: [(ParsedToolCall, TurnEngineResult.ToolDispatchRecord?)], ahead: [ActThings.Ahead],
                   read: [FileStanding], _ stem: TurnStem) async
        -> (words: String, unsettled: Bool)? {
        let done = zip(ahead, calls).compactMap { ahead, call -> ActThings.Ahead? in
            guard let record = call.1 else { return nil }
            let reply = ToolResult(record.result)
            return ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome) ? ahead : nil
        }
        let changed = done.reduce(into: Set<String>()) { $0.formUnion($1.changes) }, commanded = done.reduce(into: Set<String>()) { $0.formUnion($1.commands) }
        let touched = changed.union(commanded), seen = done.reduce(into: touched) { $0.formUnion($1.reads) }
        let beside = read.filter { $0.isAbout(seen) }.flatMap { $0.windowFacts + [$0.writerFact].compactMap { $0 } }
            + stem.owed.filesStanding.filter { $0.isAbout(commanded) }.flatMap { $0.windowFacts + [$0.writerFact].compactMap { $0 } }
        var facts = beside.filter { stem.owed.fileFactsTold.insert($0).inserted }.map { (words: $0, shows: false) }
        for standing in stem.owed.filesStanding where standing.isAbout(touched) { facts += await standing.afterWrite() }
        if let session = stem.turn.session { FilesRead.shared.read(changed.union(commanded.intersection(stem.owed.filesAsRead)), in: session) }
        guard !facts.isEmpty else { return nil }
        return ("Of the files in those calls: " + facts.map(\.words).joined(separator: " "), facts.contains { !$0.shows })
    }
}
