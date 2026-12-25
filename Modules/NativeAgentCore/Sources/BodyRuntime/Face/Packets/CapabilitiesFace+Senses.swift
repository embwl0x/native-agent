import Foundation
import SenseCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CapabilitiesFace+Senses.swift` | What I can read: the senses I grew or was given among what I learned, the built-in ones in one row, each saying more only when it is off, broken or was corrected; version, use, cost and why it was grown are its opened document |

extension CapabilitiesFace {
    nonisolated static func senseRowID(_ record: SenseRecord) -> String { "sense." + record.id + "@" + String(record.version) }

    @concurrent nonisolated static func senses(dataRoot: URL) async throws -> [PartFace.Section] {
        guard SensesHub.shared.registry != nil else {
            throw PartCallError(code: "senses_unattached", message: "I can't check what I can read. See Diagnostics for details.")
        }
        let records = try await SensesHub.shared.presentationRecords().0.sorted {
            ($0.corner.surfaceName.lowercased(), $0.id) < ($1.corner.surfaceName.lowercased(), $1.id)
        }
        let wakes = await Wakes.read(dataRoot)
        let grown = needsFirst(records.filter { $0.origin != .builtIn }.map { senseRow($0, wakes: wakes) })
        let shipped = needsFirst(records.filter { $0.origin == .builtIn }.map { senseRow($0, wakes: wakes) })
        return [.init(id: learned, rows: grown.isEmpty ? [] : [.init(id: "senses.grown", title: "What I learned to read", detail: names(grown), tone: groupTone(grown), rows: grown)]),
                .init(id: builtIn, rows: shipped.isEmpty ? [] : [.init(id: "senses", title: "What I can read", detail: names(shipped), tone: groupTone(shipped), rows: shipped)], folded: true)]
    }

    nonisolated private static func senseRow(_ record: SenseRecord, wakes: Wakes) -> PartFace.Row {
        let state: String? = switch record.status {
        case .unavailable: "Unavailable"
        case .draft: "Not ready yet"
        case .on: nil
        case .off: record.disabledBy == "owner" ? "Off, by you" : "Off"
        }
        let detail = [record.origin == .shared ? "It was shared with me." : record.grownBecause.map { TodayWords.firstSentence($0) }, record.unavailableReason,
                      record.status == .on ? wakes.sentence(record.id, declares: false) : nil,
                      record.corrections > 0 ? "I corrected it " + times(record.corrections) + "." : nil].compactMap { $0 }
        let version: [String: PartFace.Value] = ["sense_id": .string(record.id), "version": .int(Int64(record.version))]
        var actions: [PartFace.Action] = []
        if record.status != .draft {
            let on = record.status == .on
            actions.append(.init(id: "sense.switch", label: on ? "Turn off" : "Turn on",
                call: .init("sense.switch", version.merging(["value": .bool(!on)]) { _, new in new })))
        }
        if record.language != .native {
            actions.append(.init(id: "sense.share", label: "Share sense", doors: ["mac"], call: .init("sense.share", version)))
        }
        return .init(id: senseRowID(record), title: record.corner.surfaceName, detail: detail.isEmpty ? nil : detail.joined(separator: " "), value: state,
            tone: record.status == .unavailable ? .attention : record.status == .on ? (wakes.missing(record.id) ? .attention : nil) : .quiet, open: "page:capabilities/" + senseRowID(record),
            actions: actions.isEmpty ? nil : actions)
    }

    nonisolated private static func times(_ count: Int) -> String { count == 1 ? "once" : "\(count) times" }

    nonisolated static func senseDocument(_ record: SenseRecord, dataRoot: URL) async -> String {
        var lines = [record.corner.surfaceName, "\(record.origin.rawValue), version \(record.version), \(record.status.rawValue)",
                     "Used " + (record.uses == 0 ? "never" : times(record.uses)) + ", corrected " + (record.corrections == 0 ? "never" : times(record.corrections))]
        if let at = record.lastUsedAt { lines.append("Last used " + at.formatted(date: .abbreviated, time: .shortened)) }
        if let wakes = await Wakes.read(dataRoot).document(record.id) { lines.append(wakes) }
        if !record.verbs.isEmpty { lines.append("Actions: " + record.verbs.joined(separator: ", ")) }
        if let why = record.grownBecause { lines.append("Grown because: " + why) }
        if let usd = record.growthCostUSD, usd.isFinite, usd > 0 { lines.append("It cost " + usd.formatted(.currency(code: "USD")) + " to grow") }
        if let reason = record.unavailableReason { lines.append(reason) }
        return lines.joined(separator: "\n")
    }
}
