import Foundation
import PersistenceCore
import CoreSpotlight
import NativeAgentShared
// Blueprint: | `MemoryIndexer.swift` | Serializes Spotlight projection and rebuilds on generation or indexing-policy mismatch |

public actor MemoryIndexer {
    public static let defaultDomain = "memory.nativeagent"
    private let client: any SpotlightIndexClient
    private let domain: String

    public init(client: any SpotlightIndexClient, domain: String = MemoryIndexer.defaultDomain) {
        self.client = client
        self.domain = domain
    }

    public func indexRecord(id: String, text: String, kind: String?, validTo: String?) async throws {
        try MemoryStorage.validateTemporalEvidence(id: id, validFrom: nil, validTo: validTo, observedAt: nil)
        guard MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: validTo, at: Date()) else {
            try await remove(id: id)
            return
        }
        let item = Self.makeItem(id: id, text: text, kind: kind,
                                 expirationDate: validTo.flatMap(MemoryRecallScoring.parseTimestamp), domain: domain)
        try await client.index([item])
    }

    public func remove(id: String) async throws {
        try await client.delete(ids: [id])
    }

    static func makeItem(id: String, text: String, kind: String?, expirationDate: Date?, domain: String = defaultDomain) -> SpotlightItem {
        let title = String(text.prefix(80))
        let keywords: [String] = kind.map { [$0] } ?? []
        return SpotlightItem(
            id: id,
            title: title,
            contentDescription: text,
            keywords: keywords,
            domainIdentifier: domain,
            expirationDate: expirationDate
        )
    }
}

extension MemoryIndexer {
    @concurrent public static func reconcileAtLaunch(dataRoot: URL) async {
        let storage: MemoryStorage
        do {
            storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        } catch {
            nativeLog("MemoryV2 Spotlight launch storage failed: %@", String(describing: error))
            return
        }
        let generation: String
        do {
            generation = try await storage.spotlightSnapshot().fingerprint
        } catch {
            await recordProjectionFailure(
                "Spotlight launch fingerprint failed: \(error)", dataRoot: dataRoot, storage: storage)
            return
        }
        if (try? confirmsGeneration(generation, dataRoot: dataRoot)) == true { return }
        do {
            _ = try await reindex(dataRoot: dataRoot, client: liveClient(dataRoot: dataRoot))
        } catch {
            nativeLog("MemoryV2 Spotlight launch failed: %@", String(describing: error))
        }
    }

    private static let markerPrefix = "expiry-v2:"

    static func confirmsGeneration(_ generation: String, dataRoot: URL) throws -> Bool {
        let marker = markerURL(dataRoot: dataRoot)
        let data: Data
        do {
            data = try Data(contentsOf: marker)
        } catch let error as CocoaError where error.isFileAbsent {
            return false
        }
        guard let contents = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: marker.path])
        }
        return contents.trimmingCharacters(in: .whitespacesAndNewlines) == markerPrefix + generation
    }

    public static func reindex(dataRoot: URL, client: any SpotlightIndexClient) async throws -> ReindexOutcome {
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        let task = await storage.enqueueSpotlightProjection {
            do {
                return try await reindex(dataRoot: dataRoot, storage: storage, client: client)
            } catch {
                await recordProjectionFailure("Spotlight rebuild failed: \(error)", dataRoot: dataRoot, storage: storage)
                throw error
            }
        }
        return try await task.value
    }

    @concurrent private static func reindex(dataRoot: URL, storage: MemoryStorage,
                                client: any SpotlightIndexClient) async throws -> ReindexOutcome {
        let marker = markerURL(dataRoot: dataRoot)
        let snapshot = try await storage.spotlightSnapshot()

        try clearMarker(at: marker)

        try await client.deleteAll(domainIdentifier: defaultDomain)
        try await client.index(snapshot.items)

        let completedGeneration = try await storage.spotlightSnapshot().fingerprint
        guard completedGeneration == snapshot.fingerprint else {
            return .changedDuringReindex
        }
        try DurableFiles.writeDataAtomicDurable(
            Data((Self.markerPrefix + snapshot.fingerprint + "\n").utf8),
            to: marker
        )
        await storage.recordSpotlightProjectionFailure(nil)
        return .indexed(count: snapshot.items.count)
    }

    @concurrent static func recordProjectionFailure(_ message: String, dataRoot: URL, storage: MemoryStorage) async {
        var detail = String(message.prefix(2_048))
        do { try clearMarker(at: markerURL(dataRoot: dataRoot)) }
        catch { detail += "; could not invalidate Spotlight proof: \(error)" }
        await storage.recordSpotlightProjectionFailure(detail)
    }

    public static func markerURL(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent(".spotlight_reindexed", isDirectory: false)
    }

    private static func clearMarker(at marker: URL) throws {
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        try FileManager.default.removeItem(at: marker)
    }

    public static func liveClient(dataRoot: URL) -> any SpotlightIndexClient {
        if dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL {
            return SystemSpotlightIndexClient()
        }
        return MockSpotlightIndexClient()
    }
}

extension MemoryIndexer {
    public enum ReindexOutcome: Equatable, Sendable {
        case indexed(count: Int)
        case changedDuringReindex
        case failed(message: String, cause: String? = nil)
    }
}
