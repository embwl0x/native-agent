import Foundation
import SenseCore
import NativeAgentCore
import MacNerves
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AgentScreen+Senses.swift` | Read sensory coverage and recent evidence |

extension AgentScreen {
    static func sensesRows(workspace: WorkspaceOperation, dataRoot: URL, now: Date, full: Bool = false) async -> [String] {
        let reading = await sensesReading(workspace: workspace, dataRoot: dataRoot, now: now, full: full)
        for source in Set(reading.sources.values.joined()).sorted() {
            workspace.turn?.peerSteering?.mark(dataRoot: dataRoot, peer: source)
        }
        workspace.turn?.wordsRead?.bring(reading.words, text: reading.rows.joined(separator: "\n"))
        return reading.rows + reading.failures
    }

    struct SenseReading: Sendable { var rows: [String]; var failures: [String]; var sources: [Int: [String]] = [:]; var words: [String] = [] }

    static func sensesReading(workspace: WorkspaceOperation, dataRoot: URL, now: Date, full: Bool = false) async -> SenseReading {
        var abilities: [String] = [], failures: [String] = []
        do { abilities = [try await workspace.ports.tools.builtAbilities(dataRoot: dataRoot, now: now)] }
        catch {
            failures.append(readFailure(error, reason: "abilities_unavailable", remedy: Repair.reconcile(
                instruction: "Inspect the reported ability inventory failure before changing its files.",
                nextCall: .object(["tool": .string("app"), "input": .object(["item": .string("doctor")])]))))
        }
        let presenceRows = full ? [names(dataRoot).person + ": " + PersonPresence.read(dataRoot: dataRoot, now: now).line] : []
        guard let registry = SensesHub.shared.registry else {
            return .init(rows: presenceRows + abilities, failures: failures + [failureFace(.object([
                "status": .string("unavailable"), "reason": .string("sense_registry_unattached"),
                "detail": .string("The runtime has no sense registry attached."), "effects": .string("none"),
                "remedy": Repair.reconcile(instruction: "The app's runtime wiring needs repair; open doctor to inspect it.",
                    nextCall: .object(["tool": .string("app"), "input": .object(["item": .string("doctor")])]))]))])
        }
        async let records = registry.all()
        async let news = SenseNewsBoard.shared.latest(limit: SenseNewsBoard.capacity)
        let all: [SenseRecord]
        do { all = try await records }
        catch { return .init(rows: presenceRows + abilities, failures: failures + [readFailure(error,
            reason: "sense_registry_unavailable", remedy: Repair.reconcile(
            instruction: "Inspect the sense registry's reported cause before repairing it.",
            nextCall: .object(["tool": .string("app"), "input": .object(["item": .string("doctor")])])))]) }
        let active = all.filter { $0.status == .on }.sorted { $0.corner.key < $1.corner.key }
        let corners = active.prefix(full ? active.count : 5).map { full ? $0.corner.surfaceName : clip($0.corner.surfaceName, 36) }.joined(separator: ", ")
        var rows = presenceRows + abilities + ["have: " + (active.isEmpty ? "none yet" : corners)
            + (!full && active.count > 5 ? " +\(active.count - 5) more" : "")]
        let grown = all.filter { $0.origin == .grown && $0.status == .on && $0.createdAt.map { now.timeIntervalSince($0) < 86_400 } == true }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }.prefix(full ? all.count : 2)
        let shown = (await news).filter { now.timeIntervalSince($0.at) < 86_400 }.prefix(full ? Int.max : 2)
        let changes = grown.map { (full ? $0.corner.surfaceName : clip($0.corner.surfaceName, 32)) + " v\($0.version) grew" }
            + shown.map { full ? $0.summary : clip($0.summary, 60) }
        let newsSources = Set(shown.flatMap(\.sources)).sorted()
        let sources: [Int: [String]] = newsSources.isEmpty ? [:] : [rows.count: newsSources]
        rows.append("senses: " + (changes.isEmpty ? "nothing changed recently" : changes.joined(separator: " · ")))
        let watches = await SensesHub.shared.liveWatches()
        rows.append("sense watches: " + (watches.isEmpty ? "none" : watches.prefix(full ? watches.count : 5).map {
            let address = ContextSecretContentPolicy.redactedFragment($0.address)
            return (full ? address : clip(address, 60)) + " → \($0.senseID) v\($0.version) (\($0.corner.surfaceName))"
        }.joined(separator: " · ")) + (!full && watches.count > 5 ? " +\(watches.count - 5) more" : ""))
        failures += all.filter { $0.status == .unavailable }.prefix(full ? all.count : 2).map {
            failureFace(.object(["status": .string("unavailable"), "reason": .string("sense_unavailable"),
                "detail": .string($0.unavailableReason ?? "The sense is marked unavailable; no cause was retained."),
                "owner": .string($0.corner.key), "effects": .string("unknown"),
                "remedy": Repair.reconcile(instruction: "Read this sense's retained evidence before repairing or enabling it.",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("sense.versions"), "args": .object(["sense_id": .string($0
                        .id)])])]))]))
        }
        if full {
            do {
                let files = try AbilityStore(dataRoot: dataRoot).files(kind: .sense)
                rows += files.map(\.partLine)
                for record in all where !files.contains(where: { $0.id == record.id }) {
                    rows.append(try AbilityStore.File(id: record.id, kind: .sense,
                        metadata: ["record": try .fromEncodable(record)], body: "", pathExtension: "js").partLine)
                }
            } catch { failures.append(readFailure(error, reason: "sense_files_unavailable", remedy: Repair.reconcile(
                instruction: "Inspect the reported ability-file failure before changing the files.",
                nextCall: .object(["tool": .string("app"), "input": .object(["item": .string("doctor")])])))) }
        }
        return .init(rows: rows, failures: failures, sources: sources, words: Array(Set(shown.flatMap(\.words))).sorted())
    }
}
