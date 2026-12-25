import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import MindCore
// Blueprint: | `DreamBackgroundWork+Surprises.swift` | Read and render settled dream surprise evidence, and what the day's asks took |

extension DreamBackgroundWork {
    static func makeDreamSurpriseProvider(
        dataRoot: URL, cognitionRuntime: NativeCognitionRuntime, capture: SurpriseReading.Capture? = nil
    ) -> DreamSurpriseProvider {
        return { since, through in
            var reading = await SurpriseReading.read(dataRoot: dataRoot, since: since, through: through, capture: capture)
            if let failure = reading.sourceFailure { throw failure }
            await cognitionRuntime.bootstrap()
            let body = await cognitionRuntime.organismKernel.exportPersistentState()
            var violations: [String: (at: Date, line: String)] = [:]
            if let body {
                for row in body.predictionLedger.predictions.values where row.status == .violated && row.lastUpdatedAt > since && row.lastUpdatedAt <= through {
                    if let horizon = row.horizon {
                        violations[HorizonViolation.occurrence(row, epoch: body.epoch)] = (row.lastUpdatedAt, HorizonViolation(category: horizon.sourceKind).line)
                    } else {
                        violations[row.id] = (row.lastUpdatedAt, "Expected " + row.kind.humanLabel + " (" + row.sourceOrgan + "); it did not happen.")
                    }
                }
                let query = ExperienceStore.DetailQuery(sources: [HorizonViolation.source], subjects: [String(body.epoch)],
                    kinds: [HorizonViolation.kind], from: since, through: through)
                let details = try await ExperienceStore.at(dataRoot).recordedDetails(query).items
                for detail in details where detail.at > since {
                    guard let key = detail.once else { throw CocoaError(.fileReadCorruptFile) }
                    let violation = try JSONDecoder().decode(HorizonViolation.self, from: detail.row)
                    violations[key] = (detail.at, violation.line)
                }
            }
            if !violations.isEmpty {
                let newest = violations.sorted { left, right in
                    left.value.at == right.value.at ? left.key < right.key : left.value.at > right.value.at
                }
                let organism = ["Body predictions: \(violations.count) violated."] + newest.prefix(3).map { $0.value.line }
                reading.groups.append(.init(section: .organism, owner: SurpriseReading.Owner.none, kind: "organism", count: violations.count, lines: organism))
            }
            let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
            let corrections = try await storage.dreamCorrections(since: since, through: through)
            if corrections.distinct > 0 {
                let summary = "Distinct corrections (\(corrections.distinct)) and recorded occurrences (\(corrections.occurrences)) in this window."
                let examples = corrections.examples.map { row in
                    let when = row.occurrences == 0 ? "Saved in this window" : "Recorded in this window ×\(row.occurrences)"
                    return "\(when) — \(row.text)"
                }
                reading.groups.append(.init(section: .corrections, owner: SurpriseReading.Owner.none, kind: "correction_words", count: corrections.distinct,
                    lines: [summary] + examples))
            }
            return (reading.dreamBlock(), try await Met.night(dataRoot: dataRoot, since: since, through: through))
        }
    }
}
