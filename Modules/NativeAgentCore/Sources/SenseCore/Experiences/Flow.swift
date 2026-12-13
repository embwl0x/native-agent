import Synchronization
import Foundation
import NativeAgentCore
// Blueprint: | `Flow.swift` | Records and reopens unfinished work by scope, preserves landed positions and settles completion or abandonment |

public enum Flow {
    private static let idPrefix = "flow:"

    private static let unrecorded = Mutex([String: String]())

    private static func enqueue(_ root: URL, _ scope: String,
                                onOutcome: @escaping @Sendable (Result<String?, any Error>) -> Void = { _ in },
                                _ body: @escaping @Sendable (ExperienceStore) async throws -> Void) -> Task<Void, Never> {
        let key = ExperienceStore.recordIdentity(root, "flow:" + scope)
        return ExperienceStore.record(root, "flow:" + scope) { store in
            do {
                try await store.requireLandedWrites(queue: "flow:" + scope)
                try await body(store)
                unrecorded.withLock { $0[key] = nil }
                onOutcome(.success(nil))
            } catch {
                unrecorded.withLock { $0[key] = error.localizedDescription }
                onOutcome(.failure(error))
                throw error
            }
        }
    }

    private static func write(_ root: URL, _ scope: String,
                              _ body: @escaping @Sendable (ExperienceStore) async throws -> Void) async throws -> String? {
        let outcome = Mutex<Result<String?, any Error>>(.success(nil))
        await settle {
            await enqueue(root, scope, onOutcome: { result in outcome.withLock { $0 = result } }, body).value
        }
        return try outcome.withLock { $0 }.get()
    }

    public enum Mark: Codable, Sendable, Equatable {
        case stopped(landed: [String], words: String, evidence: Experience.Ref, cause: [String], birth: String)
        case finished(Experience.Ref)
        case dropped
    }

    private static func open(_ store: isolated ExperienceStore, scope: String, requireLandedWrites: Bool = false) throws -> Experience? {
        if requireLandedWrites { try store.requireLandedWrites(queue: idPrefix + scope) }
        return try store.open(claiming: ["scope: " + scope], idPrefix: idPrefix).first {
            $0.owes["finish"]?.phase.isSettled == false && $0.claims.contains { $0.claim == "scope: " + scope }
        }
    }

    public static func open(_ root: URL, scope: String) async throws -> Experience? {
        let result = Mutex<Result<Experience?, Error>>(.success(nil))
        await ExperienceStore.record(root, "flow:" + scope) { store in
            do {
                let flow = try await open(store, scope: scope, requireLandedWrites: true)
                result.withLock { $0 = .success(flow) }
            } catch {
                result.withLock { $0 = .failure(error) }
                throw error
            }
        }.value
        let key = ExperienceStore.recordIdentity(root, "flow:" + scope)
        if let failure = unrecorded.withLock({ $0[key] }) {
            throw NSError(domain: "Flow", code: 1, userInfo: [NSLocalizedDescriptionKey: "the last record of this flow failed: " + failure])
        }
        return try result.withLock { $0 }.get()
    }

    public static func landed(_ flow: Experience) -> [String] {
        guard let latest = flow.claims.last(where: { $0.claim.hasPrefix("landed@") }),
              let colon = latest.claim.range(of: ": ") else { return [] }
        let list = latest.claim[colon.upperBound...]
        return list.isEmpty ? [] : list.split(separator: ",").map(String.init)
    }

    public static func stopped(_ root: URL, scope: String, landed: [String], words: String,
                               evidence: Experience.Ref, cause: [String] = []) async throws -> String? {
        let mark = Mark.stopped(landed: landed, words: words, evidence: evidence, cause: cause, birth: idPrefix + UUID().uuidString)
        return try await write(root, scope) { store in try await Flow.mark(scope, mark, in: store, durable: true) }
    }

    public static func finished(_ root: URL, scope: String, evidence: Experience.Ref) async throws -> String? {
        try await write(root, scope) { store in try await Flow.mark(scope, .finished(evidence), in: store, durable: true) }
    }

    @discardableResult
    public static func dropped(_ root: URL, scope: String) -> Task<Void, Never> {
        ExperienceStore.record(root, "flow:" + scope, [.flow(scope, .dropped)])
    }

    static func mark(_ scope: String, _ mark: Mark, in store: isolated ExperienceStore, durable: Bool = false) throws {
        switch mark {
        case .stopped(let landed, let words, let evidence, let cause, let birth):
            guard !landed.isEmpty, try store.experience(birth) == nil else { return }
            let current = try open(store, scope: scope)
            let stops = current?.claims.filter { $0.claim.hasPrefix("landed@") }.count ?? 0
            let list = Experience.Claim(claim: "landed@\(stops + 1): " + landed.joined(separator: ","), evidence: [evidence])
            if let flow = current {
                try store.append(cause.map { .cause($0) } + [.claim(list), .evidence(evidence), .face(.init(words: words, artifacts: []))],
                                 to: flow.id, durable: durable)
            } else {
                var flow = Experience(id: birth, kind: .run, cause: cause, evidence: [evidence],
                                      face: .init(words: words, artifacts: []), owes: ["finish": .init(to: "self")],
                                      claims: [.init(claim: "scope: " + scope, evidence: []), list])
                flow.addressedTo = ["self"]
                try store.begin(flow, durable: durable)
            }
        case .finished(let evidence):
            if let flow = try open(store, scope: scope) {
                try store.append([.obligation(key: "finish", phase: .accepted, evidence: evidence)], to: flow.id, durable: durable)
            }
        case .dropped:
            if let flow = try open(store, scope: scope) {
                try store.append([.letGo(key: "finish", reason: .abandoned)], to: flow.id)
            }
        }
    }
}
