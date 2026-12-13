import Foundation
import DeskCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CarriedHabits.swift` | `CarriedHabits`: bounded trials; daily offers never bind |

package actor CarriedHabits {
    package static let shared = CarriedHabits()
    private struct Trial: Codable {
        var turn: String
        var handling: [String]
        var inputs: [String]?
        var modelCalls: Int
        var at: Date
    }
    private struct Step: Codable {
        var trials: [Trial] = []
        var offered: Date?
    }
    private struct Ledger: Codable { var steps: [String: Step] = [:] }
    private static func path(_ root: URL) -> URL { root.appendingPathComponent("mind/habits.json") }
    package static let handlingLimit = 64
    package static func argumentsDigest(_ arguments: JSONValue) throws -> String { String(try arguments.serializedSHA256().prefix(16)) }
    private static func read(_ url: URL) throws -> Ledger {
        do { return try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Ledger() }
    }
    private static func write(_ ledger: Ledger, to url: URL) throws {
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(ledger), to: url)
    }

    package func record(handle: String, turn: String, handling: [String], inputs: [String]?, modelCalls: Int, at: Date, dataRoot: URL) async {
        let url = Self.path(dataRoot)
        do {
            try await DurableFiles.withFileLock(url) {
                var ledger = try Self.read(url), step = ledger.steps[handle] ?? Step()
                guard !step.trials.contains(where: { $0.turn == turn }) else { return }
                step.trials.append(Trial(turn: turn, handling: handling.count <= Self.handlingLimit ? handling : [],
                    inputs: handling.count <= Self.handlingLimit ? inputs : [],
                    modelCalls: modelCalls, at: at))
                step.trials = Array(step.trials.suffix(8))
                ledger.steps[handle] = step
                if ledger.steps.count > 256 {
                    let oldest = ledger.steps.keys.sorted {
                        (ledger.steps[$0]?.trials.last?.at ?? .distantPast) < (ledger.steps[$1]?.trials.last?.at ?? .distantPast)
                    }
                    for id in oldest.prefix(ledger.steps.count - 256) { ledger.steps[id] = nil }
                }
                try Self.write(ledger, to: url)
            }
        } catch { nativeLog("carried handling not kept for %@: %@", handle, error.localizedDescription) }
    }

    package func suggestion(for item: DeskItem, dataRoot: URL, at: Date) async -> String? {
        guard let step = item.step, step.action == nil else { return nil }
        let url = Self.path(dataRoot)
        do {
            return try await DurableFiles.withFileLock(url) {
                var ledger = try Self.read(url)
                guard var record = ledger.steps[item.handle],
                      record.offered.map({ Calendar.current.isDate($0, inSameDayAs: at) }) != true else { return nil }
                let groups = Dictionary(grouping: record.trials.filter { !$0.handling.isEmpty }, by: { Array(Set($0.handling)).sorted() })
                guard let best = groups.sorted(by: {
                    $0.value.count == $1.value.count ? ($0.value.last?.at ?? .distantPast) > ($1.value.last?.at ?? .distantPast)
                        : $0.value.count > $1.value.count
                }).first else { return nil }
                let handling = best.key, hits = best.value
                let cHit = Double(hits.reduce(0) { $0 + $1.modelCalls }) / Double(hits.count)
                let cMiss = 1 + Double(record.trials.reduce(0) { $0 + $1.modelCalls }) / Double(record.trials.count)
                guard Expectation.stands(hits: hits.count, tries: record.trials.count, cHit: cHit, cMiss: cMiss, among: nil).stands else { return nil }
                record.offered = at; ledger.steps[item.handle] = record
                try Self.write(ledger, to: url)
                let authored = handling.count == 1 ? handling.first(where: { $0.hasPrefix("authored.") }) : nil
                let bare = try Self.argumentsDigest(.object([:]))
                let once = hits.allSatisfy { $0.handling.count == 1 && $0.inputs == [bare] }
                let direct = once ? authored : nil
                var keep = authored == nil ? " Keep that handling as an ability first." : ""
                if let authored, direct == nil {
                    keep = " It ran \(authored) more than once, or with arguments, or with inputs that were not kept: keep the arguments and repetition it needs in what you bind."
                }
                let id = try JSONValue.string("desk." + item.alias).serialize(pretty: false)
                let action = try JSONValue.string(direct ?? "<authored id>").serialize(pretty: false)
                return "You have handled it the same way \(hits.count) times, using \(handling.joined(separator: ", "))." + keep
                    + " To let it run on its own and wake you only when it needs you: queue.update {id:\(id), action:{action:\(action)}}."
            }
        } catch { nativeLog("carried habit suggestion unavailable for %@: %@", item.handle, error.localizedDescription); return nil }
    }
}
