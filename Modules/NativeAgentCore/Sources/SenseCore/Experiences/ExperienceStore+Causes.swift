import Foundation
import NativeAgentShared
// Blueprint: | `ExperienceStore+Causes.swift` | From an experience back to the turns that caused it, each by its conversation and runs: a promise to the exchange it was made in, a returned answer through the message that asked |

extension ExperienceStore {
    package struct CausingTurn: Sendable, Equatable {
        package let conversation: String
        package let runs: [String]
    }

    @concurrent package nonisolated func turns(behind id: String) async throws -> [CausingTurn] {
        guard let born = try await experience(id) else { return [] }
        var ahead = born.cause, met: Set<String> = [id], turns: [CausingTurn] = []
        while !ahead.isEmpty {
            let next = ahead.removeFirst()
            guard met.insert(next).inserted, let cause = try await experience(next) else { continue }
            guard cause.kind == .heard else { ahead += cause.cause; continue }
            let runs = cause.evidence.filter { $0.source == "run" }.map(\.id)
            guard let to = cause.owes["answer"]?.to, to.hasPrefix("conversation:"), !runs.isEmpty else { continue }
            turns.append(CausingTurn(conversation: String(to.dropFirst("conversation:".count)), runs: runs))
        }
        return turns
    }
}
