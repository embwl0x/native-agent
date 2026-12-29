import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryStatusProjection.swift` | `MemoryV2NativeStackSnapshot`: memory and embedding health, recent misses |

public enum MemoryRecoveryReadout {
    public static func afterTurnRecovery(dataRoot: URL) async -> AfterTurnMemoryRecoveryStatus {
        let owed = await AdaptiveMemoryPromoter.shared.owedMomentCount(dataRoot: dataRoot)
        return AfterTurnMemoryRecoveryStatus(status: owed.map { $0 == 0 ? "ready" : "owed" } ?? "unavailable",
                                             owedCount: owed)
    }

    @concurrent public static func getMemoryV2Status(dataRoot: URL) async throws -> MemoryV2Status {
        var memCount: Int?
        var activeCount: Int?
        var pinnedCount: Int?
        var pendingProposals: Int? = nil
        var storageReadable = false
        var storageFailure: String?
        do {
            let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
            let counts = try await storage.statusCounts()
            storageReadable = true
            memCount = counts.memories
            activeCount = counts.active
            pinnedCount = counts.pinned
            pendingProposals = counts.pendingProposals
        } catch {
            storageFailure = String(describing: error)
        }
        let runtimeSnapshot = await MemoryStore.resolvedOwner(dataRoot: dataRoot).embeddingRuntimeSnapshot()
        let effective = runtimeSnapshot?.effectiveBackend
        let isReal = (effective == ManagedEmbeddingProvider.coreMLBackend)
        let backend = runtimeSnapshot.map { "\($0.modelId)/d\($0.dimensions)" }
        let fallback: String? = {
            guard !isReal else { return nil }
            switch effective {
            case ManagedEmbeddingProvider.mockBackend:
                return "Semantic embeddings are explicitly set to mock in config/embeddings.json"
            case ManagedEmbeddingProvider.failClosedBackend:
                return """
                    bge-large-en-v1.5 semantic embeddings unavailable; recall is fail-closed. \
                    \(runtimeSnapshot?.lastLoadError ?? "Read Doctor for the model file and failure.")
                    """
            default:
                return "Semantic embedding runtime is unavailable"
            }
        }()
        return MemoryV2Status(
            status: storageReadable ? (memCount == 0 ? "empty" : "ready") : "unavailable",
            version: "swift-native",
            embedding: MemoryV2Embedding(
                activeBackend: backend,
                realSemanticAvailable: isReal,
                fallbackReason: fallback
            ),
            counts: MemoryV2Counts(
                memories: memCount,
                active: activeCount,
                pinned: pinnedCount,
                pendingProposals: pendingProposals
            ),
            afterTurn: await afterTurnRecovery(dataRoot: dataRoot),
            createdAt: NativeTimestampFormat.plainZulu(Date()),
            storageFailure: storageFailure
        )
    }

    @concurrent public static func misses(dataRoot: URL, weeks: [String], surface: String? = nil) async throws -> [MemoryMissLesson] {
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        let calendar = Calendar(identifier: .iso8601)
        let windows = try weeks.map { week -> DateInterval in
            let parts = week.components(separatedBy: "-W")
            guard parts.count == 2, let year = Int(parts[0]), let number = Int(parts[1]),
                  let start = calendar.date(from: DateComponents(weekday: 2, weekOfYear: number, yearForWeekOfYear: year)),
                  isoWeek(start) == week,
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else {
                throw MemoryStorageError.invalidTemporalEvidence("invalid correction week: \(week)")
            }
            return DateInterval(start: start, end: end)
        }
        guard let start = windows.map(\.start).min(), let end = windows.map(\.end).max() else { return [] }
        return try await storage.correctionLessons(from: start, to: end, weeks: Set(weeks), surface: surface)
    }

    public static func isoWeek(_ date: Date = Date(), ago: Int = 0) -> String {
        let date = date.addingTimeInterval(-Double(ago) * 7 * 86_400)
        let parts = Calendar(identifier: .iso8601).dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return unsafe String(format: "%04d-W%02d", parts.yearForWeekOfYear ?? 0, parts.weekOfYear ?? 0)
    }

    public static let genericSubjects: Set<String> = [
        "instruction", "correction", "preference", "policy", "user", "agent", "claude", "codex", "nativeagent",
    ]

    public static func lesson(metadata: JSONValue?, text: String) -> String {
        func tag(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4).joined(separator: "-")
        }
        var labels = [metadata?.objectValue?["correction_subject"]?.stringValue].compactMap { $0 }
        if case .object(let meta)? = metadata {
            for key in ["tags", "context_topics"] {
                guard case .array(let values)? = meta[key] else { continue }
                labels += values.compactMap { if case .string(let label) = $0 { label } else { nil } }
            }
        }
        if let label = labels.map(tag).first(where: { !$0.isEmpty && !genericSubjects.contains($0) }) {
            return label
        }
        return tag(text.split { ".,;:—(".contains($0) }.first.map(String.init) ?? text)
    }

}

public struct MemoryV2NativeStackSnapshot: Sendable, Equatable {
    public var storageReadable: Bool?
    public var coreMLModelLabel: String
    public var embedderDimensions: Int
    public var runtimeEmbedderDimensions: Int? = nil
    public var coreMLLoaded: Bool
    public var coreMLLastLoadError: String?
    public var coreMLLoadCount: Int
    public var requestedEmbeddingBackend: String
    public var effectiveEmbeddingBackend: String
    public var spotlightReindexed: Bool?
    public var spotlightIndexedCount: Int
    public var spotlightLastError: String? = nil
    public var cloudKitAccountStatus: String

    public static let empty = MemoryV2NativeStackSnapshot(
        storageReadable: nil,
        coreMLModelLabel: "bge-large-en-v1.5 (not loaded)",
        embedderDimensions: CoreMLEmbeddingProvider.bundledDimensions,
        coreMLLoaded: false,
        coreMLLastLoadError: nil,
        coreMLLoadCount: 0,
        requestedEmbeddingBackend: "unknown",
        effectiveEmbeddingBackend: "unknown",
        spotlightReindexed: nil,
        spotlightIndexedCount: 0,
        cloudKitAccountStatus: "checking…"
    )

    @concurrent public static func read(
        dataRoot: URL
    ) async -> MemoryV2NativeStackSnapshot {
        var snap = MemoryV2NativeStackSnapshot.empty
        do {
            let store = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
            _ = try await store.statusCounts()
            snap.storageReadable = true
            snap.spotlightLastError = await store.spotlightProjectionFailure
            do {
                let spotlightSnapshot = try await store.spotlightSnapshot()
                do {
                    let confirmed = try MemoryIndexer.confirmsGeneration(spotlightSnapshot.fingerprint, dataRoot: dataRoot)
                    let indexed = confirmed && snap.spotlightLastError == nil
                    snap.spotlightReindexed = indexed
                    if indexed { snap.spotlightIndexedCount = spotlightSnapshot.items.count }
                } catch {
                    snap.spotlightLastError = "Could not read the Spotlight generation marker. \(error.localizedDescription)"
                }
            } catch {
                snap.spotlightLastError = "Could not read the canonical Spotlight snapshot. \(error.localizedDescription)"
            }
        } catch {
            snap.storageReadable = false
        }

        do {
            let installed = try CoreMLEmbeddingProvider.installedExtrasModel(root: dataRoot)
            snap.coreMLModelLabel = installed.modelID
            snap.embedderDimensions = installed.dimensions
        } catch {
            snap.coreMLModelLabel = "bge-large-en-v1.5 unavailable"
        }

        snap.applyEmbeddingRuntime(await MemoryStore.resolvedOwner(dataRoot: dataRoot).embeddingRuntimeSnapshot())

        return snap
    }

    public mutating func applyEmbeddingRuntime(_ snapshot: EmbeddingRuntimeSnapshot?) {
        guard let runtime = snapshot else { return }
        runtimeEmbedderDimensions = runtime.dimensions
        requestedEmbeddingBackend = runtime.requestedBackend
        effectiveEmbeddingBackend = runtime.effectiveBackend
        coreMLLoaded = runtime.coreMLLoaded
        coreMLLastLoadError = runtime.lastLoadError
        coreMLLoadCount = runtime.loadCount
    }
}
