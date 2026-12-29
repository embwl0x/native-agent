import NativeAgentShared
import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `DeskHolds.swift` | Stopped-run reservations backed by retained checkpoints under the Desk feed lock |

public struct DeskHold: Codable, Sendable, Equatable {
    public var by: String
    public var session: String?
    public var at: Date
}

public struct DeskHoldConflict: LocalizedError, Sendable {
    public let holder: DeskHold
    let subject: String

    private var since: String { NativeTimestampFormat.fractionalUTCOffset(holder.at) }

    private func detail(_ subject: String) -> String {
        "\(subject) is held by \(holder.by), since \(since), until resumed or released. This call changed no Desk work."
    }

    public var errorDescription: String? { detail(subject) }

    public func refusal(_ subject: String? = nil) -> JSONValue {
        let next: JSONValue = .object(["tool": .string("app"), "input": .object([
            "action": .string("ability.resume"), "preview": .bool(true),
            "args": .object(["run_id": .string(String(holder.by.dropFirst(4)))])])])
        var fields: [String: JSONValue] = [
            "status": .string("refused"), "reason": .string("held_by"), "effects": .string("none"),
            "held_by": .string(holder.by), "held_since": .string(since), "held_until": .string("resumed or released"),
            "detail": .string(detail(subject ?? self.subject)),
            "remedy": .object(["kind": .string("inspect"), "owner": .string(holder.by), "next_call": next,
                "instruction": .string("Read the stopped run's question and resume it with your answer, or release its queued step.")]),
        ]
        if let session = holder.session { fields["holder_session"] = .string(session) }
        return .object(fields)
    }
}

extension DeskStore {
    private var holdsPath: URL { deskDir.appendingPathComponent("holds.json") }
    package var holdPaths: [URL] { [holdsPath, PartRunStore.directory(root: dataRoot)] }

    private func retainedRun(_ hold: DeskHold) throws -> Bool {
        try hold.by.hasPrefix("run ") && PartRunStore.exists(String(hold.by.dropFirst(4)), root: dataRoot)
    }

    @concurrent public func runHold(_ ref: String) async throws -> DeskHoldConflict? {
        try await runHold([ref])
    }

    @concurrent public func runHold(_ refs: [String]) async throws -> DeskHoldConflict? {
        try await editHolds { holds, state in
            Self.conflict(in: holds, for: refs.compactMap { Self.holdItem($0, state) })
        }
    }

    private static func conflict(in holds: [String: DeskHold], for items: [DeskItem]) -> DeskHoldConflict? {
        for item in items {
            if let hold = holds[item.handle] { return DeskHoldConflict(holder: hold, subject: "desk." + item.alias) }
        }
        return nil
    }

    @concurrent public func hold(_ refs: [String], run: String, session: String?) async throws -> [String] {
        try await editHolds { holds, state in
            var names: [String] = []
            for ref in refs {
                guard let item = Self.holdItem(ref, state), !names.contains("desk." + item.alias) else { continue }
                if let held = holds[item.handle], held.by != "run " + run { continue }
                holds[item.handle] = DeskHold(by: "run " + run, session: session, at: Date())
                names.append("desk." + item.alias)
            }
            return names
        }
    }

    @concurrent public func passHolds(run: String) async throws -> [String: DeskHold] {
        try await editHolds { holds, _ in
            let passed = holds.filter { $0.value.by == "run " + run }
            for handle in passed.keys { holds.removeValue(forKey: handle) }
            return passed
        }
    }

    @discardableResult
    @concurrent public func returnHolds(_ passed: [String: DeskHold]) async throws -> [String] {
        guard !passed.isEmpty else { return [] }
        return try await editHolds { holds, state in
            var names: [String] = []
            for item in state.items where !item.status.isTerminal {
                guard let held = passed[item.handle], holds[item.handle] == nil, try retainedRun(held) else { continue }
                holds[item.handle] = held
                names.append("desk." + item.alias)
            }
            return names.sorted()
        }
    }

    static func holdItem(_ ref: String, _ state: DeskState) -> DeskItem? {
        let key = DeskState.exactNumber(ref.trimmingCharacters(in: .whitespacesAndNewlines))
        return state.items.first { !$0.status.isTerminal && ($0.handle == key || $0.alias == key) }
    }

    func checkHoldsUnlocked(_ items: [DeskItem], in state: DeskState) throws {
        let conflict = try editHoldsUnlocked(in: state) { Self.conflict(in: $0, for: items) }
        if let conflict { throw conflict }
    }

    @concurrent private func editHolds<T: Sendable>(_ edit: @Sendable (inout [String: DeskHold], DeskState) throws -> T) async throws -> T {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            return try editHoldsUnlocked(in: state) { try edit(&$0, state) }
        }
    }

    private func editHoldsUnlocked<T: Sendable>(in state: DeskState, _ edit: (inout [String: DeskHold]) throws -> T) throws -> T {
        let path = holdsPath
        let saved = Kept<[String: DeskHold]>.at(path, empty: [:], form: .json().namingDamage {
            PersistenceCoreError.ioFailure("Desk holds at \(path.path) are unavailable: \($0.localizedDescription). Existing bytes were preserved.")
        })
        let open = Set(state.items.filter { !$0.status.isTerminal }.map(\.handle))
        return try saved.edit { holds in
            holds = try holds.filter { try open.contains($0.key) && retainedRun($0.value) }
            return try edit(&holds)
        }
    }
}
