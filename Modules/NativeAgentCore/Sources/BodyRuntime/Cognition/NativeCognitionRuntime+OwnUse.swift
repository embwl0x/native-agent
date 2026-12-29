import PersistenceCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `NativeCognitionRuntime+OwnUse.swift` | What came of the agent's own time once its subject came up with the user: what its thoughts, hours and own things left on a care, stood on or passed over |

extension NativeCognitionRuntime {
    struct OwnUse {
        let care: UUID
        let exchange: String?
        let stood: Int
        let passed: Int
    }

    func use(of care: UUID?) async throws -> (stood: Int, passed: Int) {
        guard let care, let held = await substrate.liveCare(care) else { return (0, 0) }
        return try await usage(on: [held])[held.id] ?? (0, 0)
    }

    func usage(on cares: [CognitiveCare]) async throws -> [UUID: (stood: Int, passed: Int)] {
        Dictionary(grouping: try await uses(on: cares), by: \.care).mapValues { uses in
            (uses.reduce(0) { $0 + $1.stood }, uses.reduce(0) { $0 + $1.passed })
        }
    }

    func exchangesStoodOn() async throws -> Set<String> {
        Set(try await uses(on: await substrate.livedCares() ?? []).filter { $0.stood > 0 }.compactMap(\.exchange))
    }

    private func uses(on cares: [CognitiveCare]) async throws -> [OwnUse] {
        let left = cares.flatMap { care in Self.left(on: care).map { (care: care.id, moment: $0) } }
        let counts = try await ExperienceStore.at(dataRoot).stood(left.map(\.moment.id.rawValue))
        return left.compactMap { care, moment in
            counts[moment.id.rawValue].map { OwnUse(care: care, exchange: moment.opening ?? moment.exchange, stood: $0.used, passed: $0.passed) }
        }
    }

    static func exchange(of thought: Experience, dataRoot: URL) async throws -> String? {
        guard let run = thought.thought?.run, let session = thought.thought?.session else { return nil }
        let store = ExperienceStore.at(dataRoot)
        guard let heard = try await store.experience(Experience.answer(run: run))?.cause.first,
              let row = try await store.experience(heard)?.evidence.first(where: { $0.source == DataRootPaths.transcriptSource(session) }) else { return nil }
        return session + "/" + row.id
    }

    private static func left(on care: CognitiveCare) -> [LivedMomentContext.Moment] {
        LivedMomentContext.moments(care).filter { moment in
            guard let session = moment.exchange?.prefix(while: { $0 != "/" }) else { return false }
            return session == Attention.stream || WorkConversation.handle(String(session)) != nil
        }
    }
}
