import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MemoryEmbeddingEpoch.swift` | vector-space identity, vectors with their epoch and owned convergence |

public struct MemoryEmbeddingEpoch: RawRepresentable, Sendable, Codable, Equatable, Hashable {
    public static let activationProbeText = "NativeAgent embedding epoch activation"
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(
        backend: String,
        modelID: String,
        modelArtifactDigest: String,
        tokenizerArtifactDigest: String,
        preprocessing: String,
        pooling: String,
        normalization: String,
        dimensions: Int,
        maximumSequenceLength: Int?
    ) {
        let canonical = [
            "schema=nativeagent.memory-embedding-epoch.v1",
            "backend=\(backend)",
            "model_id=\(modelID)",
            "model_artifact_sha256=\(modelArtifactDigest)",
            "tokenizer_artifact_sha256=\(tokenizerArtifactDigest)",
            "preprocessing=\(preprocessing)",
            "pooling=\(pooling)",
            "normalization=\(normalization)",
            "dimensions=\(dimensions)",
            "maximum_sequence_length=\(maximumSequenceLength.map(String.init) ?? "none")",
        ].joined(separator: "\n")
        let digest = SHA256Hex.of(Data(canonical.utf8))
        self.rawValue = "memory-embedding-v1:\(digest)"
    }

    static func sha256(file url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return SHA256Hex.of(data)
    }

    private static func byteLength(_ count: Int) -> Data {
        var big = UInt64(count).bigEndian
        return withUnsafeBytes(of: &big) { unsafe Data($0) }
    }

    static func sha256(directory url: URL) throws -> String {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let files = try FileManager.default.subpathsOfDirectory(atPath: url.path)
            .map { url.appendingPathComponent($0) }
            .filter { try $0.resourceValues(forKeys: Set(keys)).isRegularFile == true }
            .sorted { $0.path < $1.path }
        var hasher = SHA256()
        for file in files {
            let relative = file.path.replacingOccurrences(of: url.path + "/", with: "")
            let path = Data(relative.utf8)
            let contents = try Data(contentsOf: file, options: [.mappedIfSafe])
            hasher.update(data: byteLength(path.count))
            hasher.update(data: path)
            hasher.update(data: byteLength(contents.count))
            hasher.update(data: contents)
        }
        return SHA256Hex.encode(hasher.finalize())
    }
}

public struct MemoryEmbeddingBatch: Sendable, Equatable {
    public let epoch: MemoryEmbeddingEpoch
    public let vectors: [[Float]]

    public init(epoch: MemoryEmbeddingEpoch, vectors: [[Float]]) {
        self.epoch = epoch
        self.vectors = vectors
    }
}

extension MemoryStore {
    @discardableResult
    public func reconcileEmbeddingEpochAtLaunch() async -> Bool {
        await requestEmbeddingEpochReconcile()?.value ?? false
    }

    @discardableResult
    func requestEmbeddingEpochReconcile() -> Task<Bool, Never>? {
        guard !embeddingConvergenceStopped else { return nil }
        embeddingEpochDirty = true
        if let flight = embeddingEpochReconcile { return flight }
        let flight = Task(priority: .utility) { () -> Bool in
            defer { embeddingEpochReconcile = nil }
            var converged = false
            while !embeddingConvergenceStopped, !Task.isCancelled, embeddingEpochDirty {
                embeddingEpochDirty = false
                converged = await convergeEmbeddingEpoch()
            }
            return !embeddingConvergenceStopped && !Task.isCancelled && converged
        }
        embeddingEpochReconcile = flight
        return flight
    }

    private func fillOwedMemoryVectors() async throws {
        guard let embedder, let disk = storage else { throw MemoryV2Error.storageUnavailable }
        try checkEmbeddingConvergence()
        var afterRowID: Int64?
        while true {
            let owed = try await disk.memoriesOwingVectors(limit: 32, afterRowID: afterRowID)
            try checkEmbeddingConvergence()
            guard let lastRowID = owed.last?.rowID else { return }
            let batch = try await embedder.embedWithEpoch(owed.map(\.content))
            try checkEmbeddingConvergence()
            for (row, vector) in zip(owed, batch.vectors) {
                let outcome = try await disk.landOwedVector(id: row.id, content: row.content, vector: vector, epoch: batch.epoch)
                try checkEmbeddingConvergence()
                switch outcome {
                case .landed, .superseded: break
                case .archived(let reason), .archivedSteeringRefusal(let reason): nativeLog("[memory-epoch] archived %@: %@", row.id, reason)
                case .unreadable(let reason): nativeLog("[memory-epoch] unreadable owed memory %@: %@", row.id, reason)
                case .conflictingReviews(let reason): nativeLog("[memory-epoch] conflicting supersession reviews for %@: %@", row.id, reason)
                }
            }
            afterRowID = lastRowID
        }
    }

    private func fillOwedPassages(epoch: MemoryEmbeddingEpoch) async throws {
        guard let embedder, let disk = storage else { throw MemoryV2Error.storageUnavailable }
        guard embedder.modelId != "mock" else { return }
        var afterRowID: Int64?
        var unresolved = 0
        var firstFailure: (any Error)?
        while true {
            try checkEmbeddingConvergence()
            let owed = try await disk.memoriesOwingPassages(epoch: epoch, limit: 64, afterRowID: afterRowID)
            try checkEmbeddingConvergence()
            guard let lastRowID = owed.last?.rowID else { break }
            var classified: [MemoryStorage.ClassifiedPassages] = []
            for row in owed {
                try checkEmbeddingConvergence()
                guard let split = embedder.passages(of: row.content) else {
                    unresolved += 1
                    continue
                }
                guard split.epoch == epoch else { throw CancellationError() }
                classified.append(.init(row: row, split: split))
            }
            for item in try await disk.passagesToEmbed(classified) {
                try checkEmbeddingConvergence()
                let row = item.row, ranges = item.split.ranges
                do {
                    let batch = try await embedder.embedWithEpoch(ranges.map { String(row.content[$0]) })
                    try checkEmbeddingConvergence()
                    guard batch.epoch == epoch else { throw CancellationError() }
                    try await disk.landPassages(id: row.id, content: row.content, ranges: ranges, vectors: batch.vectors, epoch: epoch)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if firstFailure == nil { firstFailure = error }
                }
            }
            afterRowID = lastRowID
        }
        if let firstFailure { throw firstFailure }
        if unresolved > 0 {
            throw MemoryV2Error.underlying("The tokenizer could not determine the passages for \(unresolved) memories.")
        }
    }

    private func fillOwedTombstoneVectors() async throws {
        guard let embedder, let disk = storage else { throw MemoryV2Error.storageUnavailable }
        while true {
            try checkEmbeddingConvergence()
            let owed = try await disk.tombstonesOwingVectors(limit: 32)
            try checkEmbeddingConvergence()
            guard !owed.isEmpty else { return }
            let batch = try await embedder.embedWithEpoch(owed.map(\.content))
            try checkEmbeddingConvergence()
            var moved = 0
            for (row, vector) in zip(owed, batch.vectors) {
                if try await disk.landOwedTombstoneVector(hash: row.hash, content: row.content, vector: vector, epoch: batch.epoch) { moved += 1 }
                try checkEmbeddingConvergence()
            }
            guard moved > 0 else { return }
        }
    }

    private func convergeEmbeddingEpoch() async -> Bool {
        do {
            try checkEmbeddingConvergence()
            try await warmUpEmbedder()
            try checkEmbeddingConvergence()
            let state = try await memoryEmbeddingEpochState()
            try checkEmbeddingConvergence()
            guard let providerEpoch = try embeddingEpoch() else {
                return false
            }
            if state.activeEpoch != providerEpoch.rawValue || state.dimensions != embedder?.dimensions,
               let report = try await reconcileMemoryEmbeddingEpoch() {
                try checkEmbeddingConvergence()
                nativeLog("[memory-epoch] activated %@ across %d canonical rows", report.epoch, report.total)
            }
            try await fillOwedTombstoneVectors()
            try await fillOwedMemoryVectors()
            try await fillOwedPassages(epoch: providerEpoch)
            try checkEmbeddingConvergence()
            return true
        } catch is CancellationError {
            return false
        } catch {
            nativeLog("[memory-epoch] convergence failed: %@", String(describing: error))
            return false
        }
    }
}
