import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SenseHelperProcess+Watch.swift` | Source observation lifecycle, change delivery and watch draining |

extension SenseHelperProcess {
    func resetObservation() {
        observationGeneration = UUID()
        observation?.cancel(); observation = nil
        observedSource = nil; pendingChange = nil; watching = false
    }

    func receiveChange(_ change: SenseSourceChange, generation: UUID) async {
        guard !stopped, !Task.isCancelled, generation == observationGeneration else { return }
        if case .absent = change {
            // Checked absence supplies no helper bytes; retain the source watch and report absence through sense news.
            do {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key,
                    summary: "Watched path is absent.", at: Date()))
                pendingChange = nil
                sourceUnavailable = false
            } catch {
                await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
            }
            return
        }
        guard case .changed(let material, _, _) = change else {
            if case .unavailable(let failure) = change {
                sourceUnavailable = true
                do {
                    try await postNews(SenseNews(senseID: record.id, version: record.version,
                        address: sourceAddress ?? record.corner.key,
                        summary: "Source observation unavailable: " + failure.message, at: Date()))
                } catch {
                    await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
                }
            }
            return
        }
        if sourceUnavailable {
            do {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key, summary: "Source observation available again.", at: Date()))
                sourceUnavailable = false
            } catch {
                await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
                return
            }
        }
        if case .app = record.corner, let content = Self.appObservation(material) {
            guard content != lastAppObservation else { return }
            lastAppObservation = content
        }
        pendingChange = material
        if pending == nil, watching { onSourceChange() }
    }

    func observationEnded(_ generation: UUID) async {
        guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
        observation = nil; observedSource = nil; pendingChange = nil; watching = false
        let summary: String
        switch record.corner {
        case .site: summary = "Stopped following this site because its Chrome source events ended."
        case .app: summary = "Stopped following this corner because its source events ended."
        case .fileKind, .stream, .need: summary = "Stopped following this file because its source events ended."
        }
        do {
            try await postNews(SenseNews(senseID: record.id, version: record.version,
                address: sourceAddress ?? record.corner.key, summary: summary, at: Date()))
        } catch {
            await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
            return
        }
        guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
        await terminate(failure: nil)
    }

    static func appObservation(_ material: SenseMaterial) -> JSONValue? {
        guard case .accessibility(.object(var fields)) = material else { return nil }
        // Selection-frame changes are bookkeeping and must not become world news.
        fields.removeValue(forKey: "frame_id")
        // Compare the same app content fields for baseline and events; subscription coverage belongs to the observer.
        fields.removeValue(forKey: "ax_watch_coverage")
        return .object(fields)
    }

    func drainChange() async {
        guard !stopped, watching, pending == nil, pendingChange != nil, let source = observedSource else { return }
        let generation = observationGeneration
        do {
            if let registry = SensesHub.shared.registry {
                guard let current = try await registry.sense(for: record.corner), current.id == record.id,
                      current.version == record.version, current.status == .on else {
                    await stop(); return
                }
            }
            guard !stopped, !Task.isCancelled, pending == nil,
                  watching && observationGeneration == generation, let material = pendingChange else { return }
            pendingChange = nil
            let previousNews = newsGeneration
            let outcome = await request(.watch, source: source, operation: .init(turn: nil, passive: true), changed: material)
            guard !stopped, !Task.isCancelled, observationGeneration == generation else { return }
            if case .failed(let failure) = outcome {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key,
                    summary: """
                        Live change could not be read: \(ContextSecretContentPolicy.redactedFragment(failure.code)): \
                        \(ContextSecretContentPolicy.redactedFragment(failure.message))
                        """, at: Date()))
            } else if case .app = record.corner, newsGeneration == previousNews {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key, summary: "App view changed.", at: Date(),
                    changeID: UUID().uuidString))
            }
        } catch {
            guard !stopped, !Task.isCancelled, observationGeneration == generation else { return }
            await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
        }
    }
}
