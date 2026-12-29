import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SenseHelperProcess+Watch.swift` | Source observation lifecycle, change delivery and watch draining |

extension SenseHelperProcess {
    func resetObservation() {
        observationGeneration = UUID()
        observation?.cancel(); observation = nil
        observedSource = nil; pendingChange = nil; watchSettled = false
        fileObservationEvents = nil
        fileObservationFailure = nil
        lastSkippedFileLinks = 0
    }

    func receiveChange(_ change: SenseSourceChange, generation: UUID, initial: Bool = false) async {
        guard !stopped, !Task.isCancelled, generation == observationGeneration else { return }
        if case .absent(let edge, let events) = change {
            fileObservationEvents = events
            fileObservationFailure = nil
            pendingChange = nil
            if !sourceUnavailable, let edge, await edge.isSelfWrite { return }
            guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
            do {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key,
                    summary: "Watched path is absent.", at: Date(), whose: []))
                sourceUnavailable = false
                lastSkippedFileLinks = 0
            } catch {
                await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
            }
            return
        }
        guard case .changed(let material, let file, let edge) = change else {
            if case .unavailable(let failure) = change {
                fileObservationEvents = nil
                fileObservationFailure = failure
                sourceUnavailable = true
                if case .fileKind = record.corner, !watchSettled { return }
                do {
                    try await postNews(SenseNews(senseID: record.id, version: record.version,
                        address: sourceAddress ?? record.corner.key,
                        summary: "Source observation unavailable: " + failure.message, at: Date(), whose: []))
                } catch {
                    await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
                }
            }
            return
        }
        if let file {
            fileObservationEvents = file.events
            fileObservationFailure = nil
            pendingChange = nil
            if !sourceUnavailable, let edge, await edge.isSelfWrite { return }
            guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
        }
        if sourceUnavailable {
            do {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key, summary: "Source observation available again.", at: Date(), whose: []))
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
        let skippedLinks = file?.skippedLinks ?? 0
        if skippedLinks != lastSkippedFileLinks {
            lastSkippedFileLinks = skippedLinks
            if skippedLinks > 0 {
                do {
                    try await postNews(SenseNews(senseID: record.id, version: record.version, address: sourceAddress ?? record.corner.key,
                        summary: "Skipped symbolic links while watching the folder (\(skippedLinks) total).", at: Date(), whose: []))
                } catch {
                    await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
                    return
                }
            }
        }
        if initial, file?.isDirectory == true, case .file(let path, _, _) = material {
            guard skippedLinks == 0, SenseMaterial.packageExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { return }
        }
        pendingChange = material
        if pending == nil, isFollowing() { onSourceChange() }
    }

    func observationEnded(_ generation: UUID) async {
        guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
        let wasFollowing = watchSettled
        observation = nil; observedSource = nil; pendingChange = nil; watchSettled = false
        fileObservationEvents = nil
        if case .fileKind = record.corner, !wasFollowing { return }
        let summary: String
        switch record.corner {
        case .site: summary = "Stopped following this site because its Chrome source events ended."
        case .app: summary = "Stopped following this corner because its source events ended."
        case .fileKind, .stream, .need: summary = "Stopped following this file because its source events ended."
        }
        do {
            try await postNews(SenseNews(senseID: record.id, version: record.version,
                address: sourceAddress ?? record.corner.key, summary: summary, at: Date(), whose: []))
        } catch {
            await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
            return
        }
        guard generation == observationGeneration, !stopped, !Task.isCancelled else { return }
        await terminate(failure: nil)
    }

    static func appObservation(_ material: SenseMaterial) -> JSONValue? {
        guard case .accessibility(.object(var fields)) = material else { return nil }
        fields.removeValue(forKey: "frame_id")
        fields.removeValue(forKey: "ax_watch_coverage")
        return .object(fields)
    }

    func drainChange() async {
        guard isFollowing(), pending == nil, pendingChange != nil, let source = observedSource else { return }
        let generation = observationGeneration
        do {
            if let registry = SensesHub.shared.registry {
                guard let current = try await registry.sense(for: record.corner), current.id == record.id,
                      current.version == record.version, current.status == .on else {
                    await stop(); return
                }
            }
            guard isFollowing(), !Task.isCancelled, pending == nil,
                  observationGeneration == generation, let material = pendingChange else { return }
            pendingChange = nil
            let outcome = await request(.watch, source: source, operation: .init(turn: nil, passive: true), changed: material)
            guard !stopped, !Task.isCancelled, observationGeneration == generation else { return }
            if case .failed(let failure) = outcome {
                try await postNews(SenseNews(senseID: record.id, version: record.version,
                    address: sourceAddress ?? record.corner.key,
                    summary: """
                        Live change could not be read: \(ContextSecretContentPolicy.redactedFragment(failure.code)): \
                        \(ContextSecretContentPolicy.redactedFragment(failure.message))
                        """, at: Date()))
            }
        } catch {
            guard !stopped, !Task.isCancelled, observationGeneration == generation else { return }
            await terminate(failure: HelperSenseRunner.failure(error, provenance: SenseProvenance(record: record)))
        }
    }
}
