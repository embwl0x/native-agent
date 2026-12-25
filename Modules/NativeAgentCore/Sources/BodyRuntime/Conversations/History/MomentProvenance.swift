import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MomentProvenance.swift` | `MomentProvenance`: who a moment came from, read from its saved speakers, their steering stamps and its origin. Everyone in it who is not the user is named, someone nobody recorded among them, and its words and title are for this room and for whoever opens it only while the user trusts each of them |

struct MomentProvenance: Sendable {
    enum Asker: Sendable, Equatable {
        case person(participant: JSONValue?, scope: JSONValue?)
        case agent
        case itself
    }

    private static let unrecorded = "unrecorded"

    let askers: [Asker]
    private let sources: Set<String>?

    init(_ rows: some Sequence<HistoryChatMessage>) {
        let spoken = rows.filter { ["user", "assistant"].contains($0.replayShape.role) && !$0.replayShape.isTool }
        askers = spoken.filter { $0.replayShape.role == "user" }.map(Self.asker)
        sources = Self.sources(spoken)
    }

    var persons: [Asker] { askers.filter { if case .person = $0 { true } else { false } } }

    func others(than owner: String?) -> Set<String> {
        persons.filter { !Self.isUsers($0, owner: owner) }.reduce(into: sources ?? [Self.unrecorded]) { others, asker in
            guard case .person(let participant, _) = asker else { return }
            others.insert(participant?.stringValue ?? Self.unrecorded)
        }
    }

    static func words(of others: Set<String>, standBy trust: PeerDataTaint.TrustRead) -> Bool {
        others.allSatisfy { trust.ownerTrusts(trust.principal($0)) }
    }

    private static func isUsers(_ asker: Asker, owner: String?) -> Bool {
        guard case .person(let participant, let scope) = asker else { return false }
        if participant == .string("local_operator") { return true }
        guard let owner else { return false }
        return participant == .string("telegram:" + owner) && scope == .string(owner + "\u{1F}")
    }

    private static func asker(_ row: HistoryChatMessage) -> Asker {
        if row.row.line.mine || SessionHistoryPromptRenderer.opensOwnThought(row) || row.facts["mechanicalKind"] != nil { return .itself }
        if row.row.line.contact { return .agent }
        let binding = ConversationHistory.continuityBinding(role: "user", metadata: row.facts)?.objectValue
        return .person(participant: binding?["participant"], scope: binding?["scope"])
    }

    private static func sources(_ spoken: [HistoryChatMessage]) -> Set<String>? {
        guard !spoken.isEmpty else { return nil }
        var sources: Set<String> = []
        for row in spoken {
            guard row.facts["untrusted_sources"]?.arrayValue != nil else { return nil }
            let origin = row.facts["origin"]?.objectValue, line = row.row.line
            let elsewhere = ["peerSources", "elevatedPeerSources"].flatMap { origin?[$0]?.arrayValue?.compactMap(\.stringValue) ?? [] }
            sources.formUnion(line.steeredBy + line.speakers + elsewhere)
        }
        return sources
    }
}
