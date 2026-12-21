import Foundation
import NativeAgentCore

// Blueprint: | `RepairOwed.swift` | Repair births preserve steering and failed operations, settle on matching evidence and allow deliberate release |

public enum RepairOwed {
    public struct Owing: Codable, Sendable, Equatable {
        public var debt: Experience
        public var receipt: Experience?
        public var operation: String
        public var owner: String
        public var met: Experience.Ref?
        public var also: [ExperienceStore.Change] = []

        public init(debt: Experience, receipt: Experience? = nil, operation: String, owner: String, met: Experience.Ref?,
                    also: [ExperienceStore.Change] = []) {
            self.debt = debt
            self.receipt = receipt
            self.operation = operation
            self.owner = owner
            self.met = met
            self.also = also
        }
    }

    public enum Move: Codable, Sendable, Equatable {
        case owe(Owing)
        case settle(operation: String, evidence: Experience.Ref, owedBy: String? = nil, run: RepairDebt.AbilityRun? = nil)
        case settleOwner(String, evidence: Experience.Ref)
        case letGo(operation: String, reason: ObligationPhase.LetGo, words: String)
    }

    public static func isOwed(_ experience: Experience) -> Bool {
        guard experience.owes["repair"]?.phase.isSettled == false else { return false }
        return experience.kind != .act || isOwed(action: experience.outcome?.domain, status: experience.outcome?.status,
                                                effects: experience.outcome?.effects)
    }

    package static func oweChecked(_ dataRoot: URL, id: String, kind: Experience.Kind, steeredBy: [String] = ["unrecorded"],
                                   evidence: [Experience.Ref], operation: String, owner: String, words: String) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            ExperienceStore.record(dataRoot, "repair:" + operation) { store in
                do {
                    try await store.requireLandedWrites(queue: "repair:" + operation)
                    let report = Experience(id: id + ":" + UUID().uuidString.lowercased(), kind: kind, evidence: evidence,
                        outcome: .init(domain: operation, status: "failed", effects: Experience.Effects.none),
                        addressedTo: ["self"], steeredBy: steeredBy)
                    try await owe(store, id: id, kind: kind, operation: operation, owner: owner, words: words, receipt: report, durable: true)
                    completion.resume()
                } catch { completion.resume(throwing: error) }
            }
        }
    }

    package static func isOwed(action: String?, status: String?, effects: Experience.Effects?, refusedBeforeExecution: Bool = false) -> Bool {
        guard effects == Experience.Effects.none else { return true }
        return action != "agent.verify" && !refusedBeforeExecution
            && !["refused", "not_run", "invalid_arguments", "unknown_contact"].contains(status ?? "")
    }

    public static func openDebt(_ store: isolated ExperienceStore, operation: String, owner: String) throws -> Experience? {
        try openDebts(store, operation: operation, owner: owner).first
    }

    private static func openDebts(_ store: isolated ExperienceStore, operation: String, owner: String) throws -> [Experience] {
        try store.open(claiming: ["operation: " + operation]).filter { owed in
            isOwed(owed) && RepairDebt(owed).matches(operation: operation, owner: owner)
        }
    }

    public static func owing(id: String, kind: Experience.Kind, steeredBy: [String] = ["unrecorded"], cause: [String] = [],
                             evidence: [Experience.Ref] = [], operation: String, owner: String, words: String?,
                             lever: String? = nil, nextCall: String? = nil, tap: String? = nil, status: String = "failed",
                             receipt: Experience? = nil, run: RepairDebt.AbilityRun? = nil) -> Owing {
        let destination = tap == nil ? "self" : "person"
        var debt = receipt ?? Experience(id: id + ":" + UUID().uuidString.lowercased(), kind: kind, cause: cause, evidence: evidence,
                                         outcome: .init(domain: operation, status: status, effects: Experience.Effects.none),
                                         addressedTo: [destination], steeredBy: steeredBy)
        debt.face = words.map { Experience.Face(words: $0, artifacts: []) }
        debt.owes["repair"] = .init(to: destination)
        let repair = RepairDebt(owner: owner, operation: operation, lever: lever, nextCall: nextCall, tap: tap, run: run)
        debt.claims = (receipt?.claims ?? []) + repair.claims
        return Owing(debt: debt, receipt: receipt, operation: operation, owner: owner,
                     met: .init(source: receipt == nil ? "repeat" : "act", id: receipt?.id ?? id))
    }

    @discardableResult
    public static func owe(_ dataRoot: URL, id: String, kind: Experience.Kind, steeredBy: [String] = ["unrecorded"], cause: [String] = [],
                           evidence: [Experience.Ref] = [], operation: String, owner: String, words: String,
                           lever: String? = nil, nextCall: String? = nil, tap: String? = nil, status: String = "failed",
                           run: RepairDebt.AbilityRun? = nil) -> Task<Void, Never> {
        ExperienceStore.record(dataRoot, "repair:" + operation, [.repair(.owe(owing(id: id, kind: kind, steeredBy: steeredBy, cause: cause,
            evidence: evidence, operation: operation, owner: owner, words: words, lever: lever, nextCall: nextCall, tap: tap, status: status, run: run)))])
    }

    public static func owe(_ store: isolated ExperienceStore, id: String, kind: Experience.Kind, steeredBy: [String] = ["unrecorded"],
                           cause: [String] = [], evidence: [Experience.Ref] = [], operation: String, owner: String, words: String?,
                           lever: String? = nil, nextCall: String? = nil, tap: String? = nil, status: String = "failed",
                           receipt: Experience? = nil, durable: Bool = false) throws {
        try owe(owing(id: id, kind: kind, steeredBy: steeredBy, cause: cause, evidence: evidence, operation: operation, owner: owner,
                      words: words, lever: lever, nextCall: nextCall, tap: tap, status: status, receipt: receipt), in: store, durable: durable)
    }

    static func move(_ move: Move, in store: isolated ExperienceStore) throws {
        switch move {
        case .owe(let owing): try owe(owing, in: store)
        case .settle(let operation, let evidence, let owedBy, let run):
            if let owedBy, try openDebts(store, operation: operation, owner: owedBy).isEmpty { return }
            try settle(store, operation: operation, evidence: evidence, run: run)
        case .settleOwner(let owner, let evidence):
            for owed in try store.open(claiming: ["owner: " + owner]) where owed.owes["repair"]?.phase.isSettled == false {
                let repair = RepairDebt(owed)
                guard repair.owner == owner, !repair.requiresRun else { continue }
                try store.append([.obligation(key: "repair", phase: .accepted, evidence: evidence)], to: owed.id)
            }
        case .letGo(let operation, let reason, let words):
            for owed in try store.open(claiming: RepairDebt.settlingLines(operation)) where owed.owes["repair"]?.phase.isSettled == false
                && RepairDebt(owed).concerns(operation) {
                try store.append([.claim(.init(claim: "let go: " + words, evidence: [])), .letGo(key: "repair", reason: reason)], to: owed.id)
            }
        }
    }

    private static func owe(_ owing: Owing, in store: isolated ExperienceStore, durable: Bool = false) throws {
        if try store.experience(owing.debt.id)?.owes["repair"] != nil { return }
        let found: Experience?
        do {
            let incoming = RepairDebt(owing.debt)
            found = try openDebts(store, operation: owing.operation, owner: owing.owner).first {
                let prior = RepairDebt($0)
                return prior.requiresRun == incoming.requiresRun && prior.failed == incoming.failed
            }
        } catch {
            if let receipt = owing.receipt { try store.begin(receipt, durable: durable) }
            throw error
        }
        guard let open = found else {
            try store.begin(owing.debt, durable: durable)
            if !owing.also.isEmpty { try store.append(owing.also, to: owing.debt.id, durable: durable) }
            return
        }
        if let receipt = owing.receipt { try store.begin(receipt, durable: durable) }
        var events = owing.met.map { [ExperienceStore.Change.evidence($0)] } ?? []
        if var face = owing.debt.face, open.face?.words != face.words,
           Set(owing.debt.steeredBy ?? ["unrecorded"]).isSubset(of: open.steeredBy ?? ["unrecorded"]) {
            face.row?.id = open.id
            events.append(.face(face))
        }
        events += owing.also
        if !events.isEmpty { try store.append(events, to: open.id, durable: durable) }
    }

    @discardableResult
    public static func attempt<T>(_ dataRoot: URL, operation: String, owner: String, lever: String? = nil,
                                  nextCall: String? = nil, tap: String? = nil,
                                  words: (any Error) -> String, _ body: () throws -> T) rethrows -> T {
        do {
            let value = try body()
            settle(dataRoot, operation: operation, evidence: .init(source: "attempt", id: UUID().uuidString.lowercased()))
            return value
        } catch let stopped as CancellationError {
            throw stopped
        } catch {
            owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .act, operation: operation, owner: owner,
                words: words(error), lever: lever, nextCall: nextCall, tap: tap)
            throw error
        }
    }

    @discardableResult
    public static func attempt<T>(_ dataRoot: URL, operation: String, owner: String, lever: String? = nil,
                                  nextCall: String? = nil, tap: String? = nil,
                                  words: (any Error) -> String, _ body: () async throws -> T) async rethrows -> T {
        do {
            let value = try await body()
            settle(dataRoot, operation: operation, evidence: .init(source: "attempt", id: UUID().uuidString.lowercased()))
            return value
        } catch let stopped as CancellationError {
            throw stopped
        } catch {
            owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .act, operation: operation, owner: owner,
                words: words(error), lever: lever, nextCall: nextCall, tap: tap)
            throw error
        }
    }

    public static func settle(_ store: isolated ExperienceStore, operation: String, evidence: Experience.Ref,
                              run: RepairDebt.AbilityRun? = nil) throws {
        for owed in try store.open(claiming: RepairDebt.settlingLines(operation)) where owed.owes["repair"]?.phase.isSettled == false {
            let recovery = RepairDebt(owed).recovery(by: operation, run: run)
            var changes: [ExperienceStore.Change] = []
            if let words = recovery.words {
                let claim = RepairDebt.comparison + words
                if !owed.claims.contains(where: { $0.claim == claim }) {
                    changes.append(.claim(.init(claim: claim, evidence: [evidence])))
                }
            }
            if recovery.accepted { changes.append(.obligation(key: "repair", phase: .accepted, evidence: evidence)) }
            if !changes.isEmpty { try store.append(changes, to: owed.id) }
        }
    }

    package static func settleChecked(_ dataRoot: URL, operation: String, owner: String, evidence: Experience.Ref) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            ExperienceStore.record(dataRoot, "repair:" + operation) { store in
                do {
                    try await store.requireLandedWrites(queue: "repair:" + operation)
                    for owed in try await openDebts(store, operation: operation, owner: owner) where !RepairDebt(owed).requiresRun {
                        try await store.append([.obligation(key: "repair", phase: .accepted, evidence: evidence)], to: owed.id, durable: true)
                    }
                    completion.resume()
                } catch { completion.resume(throwing: error) }
            }
        }
    }

    package static func oweChecked(_ dataRoot: URL, id: String, kind: Experience.Kind, operation: String, owner: String, words: String,
                                   nextCall: String? = nil) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            ExperienceStore.record(dataRoot, "repair:" + operation) { store in
                do {
                    try await store.requireLandedWrites(queue: "repair:" + operation)
                    try await owe(store, id: id, kind: kind, operation: operation, owner: owner, words: words, nextCall: nextCall)
                    completion.resume()
                } catch { completion.resume(throwing: error) }
            }
        }
    }

    @discardableResult
    public static func settle(_ dataRoot: URL, owner: String, after operation: String, evidence: Experience.Ref) -> Task<Void, Never> {
        ExperienceStore.record(dataRoot, "repair:" + operation, [.repair(.settleOwner(owner, evidence: evidence))])
    }

    @discardableResult
    public static func settle(_ dataRoot: URL, operation: String, evidence: Experience.Ref,
                              run: RepairDebt.AbilityRun? = nil) -> Task<Void, Never> {
        ExperienceStore.record(dataRoot, "repair:" + operation, [.repair(.settle(operation: operation, evidence: evidence, run: run))])
    }

    @discardableResult
    public static func letGo(_ dataRoot: URL, operation: String, reason: ObligationPhase.LetGo, because words: String) -> Task<Void, Never> {
        ExperienceStore.record(dataRoot, "repair:" + operation, [.repair(.letGo(operation: operation, reason: reason, words: words))])
    }
}
