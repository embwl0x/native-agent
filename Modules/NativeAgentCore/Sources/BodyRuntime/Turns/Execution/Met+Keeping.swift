import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Met+Keeping.swift` | After a turn, while nobody waits: the asks of the last weeks that stand without a vector get one, made from the ask's own words without the header a door put before another agent's, an ask whose words say next to nothing by themselves is kept without |

extension Met {
    private static let weeks: TimeInterval = 35 * 86_400

    @concurrent static func keep(dataRoot: URL, while quiet: @Sendable () -> Bool) async {
        let store = ExperienceStore.at(dataRoot), memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
        do {
            await store.drained()
            let epoch = try await memory.embedQueriesWithEpoch([]).epoch
            let since = Date().addingTimeInterval(-weeks)
            var made = 0
            while quiet(), !Task.isCancelled {
                let asks = try await store.unmet(since: since, epoch: epoch.rawValue, limit: 16)
                guard !asks.isEmpty else { break }
                var kept: [ExperienceStore.Asked] = [], alone: [(ask: ExperienceStore.Asked, words: String)] = []
                let said = asks.map { $0.face.map { ownWords($0.words) } }
                let weights = try ChatHistoryIndex.shared(dataRoot: dataRoot).picture().weights(of: said.map { $0 ?? "" })
                for (at, heard) in asks.enumerated() {
                    let door = heard.evidence.first { $0.source == "door" }?.id
                    let audience = Meeting.audience(heard.attribution, from: heard.face?.from, door: door, steeredBy: heard.steeredBy)
                    let ask = ExperienceStore.Asked(heard: heard.id, conversation: heard.owes["answer"].map(conversation) ?? "", audience: audience ?? "")
                    guard audience != nil, let words = said[at], weights[at] >= ChatHistoryIndex.tellingWeight,
                          let first = await memory.queryPassages(of: words.trimmingCharacters(in: .whitespacesAndNewlines)).first,
                          !first.isEmpty else {
                        kept.append(ask)
                        continue
                    }
                    alone.append((ask, first))
                }
                if !alone.isEmpty {
                    let read = try await memory.embedQueriesWithEpoch(alone.map(\.words))
                    guard read.epoch == epoch else { break }
                    for (item, vector) in zip(alone, read.vectors) {
                        var ask = item.ask
                        (ask.epoch, ask.vector) = (epoch.rawValue, vector)
                        kept.append(ask)
                    }
                }
                try await store.met(kept)
                made += alone.count
            }
            guard made > 0 else { return }
            try await store.refreshServed()
            nativeLog("%d earlier asks have their vectors", made)
        } catch is CancellationError {
        } catch { nativeLog("Meetings wait for the next quiet moment: %@", error.localizedDescription) }
    }

    static func ownWords(_ heard: String) -> String {
        guard heard.hasPrefix(PeerTurnEffectPolicy.turnHeaderOpening) || heard.hasPrefix(AgentBridgeSurface.replyOpening) else { return heard }
        return AgentBridgeSurface.message(inTurn: heard) ?? heard
    }

    private static func conversation(_ answer: Experience.Obligation) -> String {
        answer.to.hasPrefix("conversation:") ? String(answer.to.dropFirst("conversation:".count)) : ""
    }
}
