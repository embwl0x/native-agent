import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `WaitingFace+Reading.swift` | What waits on the user as facts a page reads (`waiting`), and as the agent reads it: a turn shown a matter another agent's words are in is marked with whose they are, and a passing glance names such a matter without its words |

extension WaitingFace {
    var facts: JSONValue {
        .object(["count": count.map { .int(Int64($0)) } ?? .null, "readable": .bool(isWhole),
                 "unavailable": .array(unavailable.map(JSONValue.string)), "matters": .array(matters.map(\.facts))])
    }

    func mark(_ shown: some Sequence<String>, turn: Turn?, dataRoot: URL) {
        guard let steering = turn?.peerSteering else { return }
        let sources = readingSources
        for source in Set(shown.flatMap { sources[$0] ?? [] }).sorted() { steering.mark(dataRoot: dataRoot, peer: source) }
    }
}

extension WaitingMatter {
    var facts: JSONValue {
        .object(["kind": .string(kind.rawValue), "ref": .string(ref), "row": .string(rowID), "title": .string(title), "line": .string(line),
                 "state": .string(state), "at": since.isEmpty ? .null : .string(since), "open": open.map(JSONValue.string) ?? .null,
                 "records": .array(records.sorted().map(JSONValue.string)), "sources": .array(sources.map(JSONValue.string))])
    }

    func glanced(dataRoot: URL) -> String {
        guard !sources.isEmpty else { return title }
        let trust = PeerTrust.read(sources, dataRoot: dataRoot)
        return sources.allSatisfy { trust.ownerTrusts(trust.principal($0)) } ? title : "a request with another agent's words in it"
    }
}
