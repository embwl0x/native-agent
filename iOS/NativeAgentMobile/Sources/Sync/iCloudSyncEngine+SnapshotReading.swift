import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+SnapshotReading.swift` | Local CloudKit cache reads, strict document decoding and per-file read health |

enum SnapshotReadHealth: Equatable, Sendable {
    case fine
    case readFailed(reason: String)
}

typealias SnapshotReading<Value> = (value: Value?, health: SnapshotReadHealth?)

extension Dictionary where Key == String, Value == SnapshotReadHealth {
    func damageSentence(for filenames: Set<String>? = nil) -> String? {
        let damaged = keys.sorted().filter { filenames?.contains($0) ?? true }
        guard !damaged.isEmpty else { return nil }
        let failures = damaged.compactMap { filename -> String? in
            guard case .readFailed(let reason) = self[filename] else { return nil }
            return "\(NAMobileSnapshotGroup.snapshotPageName(filename)) couldn't be read: \(reason)"
        }
        return failures.isEmpty ? nil : failures.joined(separator: ". ")
    }
}

extension iCloudSyncEngine {
    func acceptSnapshot<T>(_ read: SnapshotReading<T>, named filename: String) -> T? {
        if let state = read.health {
            if state == .fine { snapshotHealth.removeValue(forKey: filename) }
            else { snapshotHealth[filename] = state }
        }
        return read.value
    }

    nonisolated static func loadSnapshot<T: Decodable & Sendable>(named filename: String, in dir: URL) async -> SnapshotReading<T> {
        await loadSnapshot(named: filename, in: dir) { data in
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(T.self, from: data)
        }
    }

    nonisolated static func loadSnapshot<T: Sendable>(
        named filename: String, in dir: URL, decode: @escaping @Sendable (Data) throws -> T
    ) async -> SnapshotReading<T> {
        guard !Task.isCancelled else { return (nil, nil) }
        do {
            let result: SnapshotReading<T> = try await VolumeIO.run {
                let read = loadSnapshotData(named: filename, in: dir)
                guard let data = read.value else { return (nil, read.health) }
                do { return (try decode(data), .fine) }
                catch { return (nil, .readFailed(reason: """
                    I couldn't read the published snapshot. \(error.localizedDescription) Refresh reads the same copy. \
                    Ask me on the Mac to run doctor.repair for icloud_bridge_state.
                    """)) }
            }
            return Task.isCancelled ? (nil, nil) : result
        } catch is CancellationError { return (nil, nil) }
        catch { return (nil, .readFailed(reason: error.localizedDescription)) }
    }

    private nonisolated static func loadSnapshotData(named filename: String, in dir: URL) -> SnapshotReading<Data> {
        let url = dir.appendingPathComponent(filename)
        let maxBytes = snapshotReadLimitBytes(named: filename)
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileSize = attrs[.size] as? NSNumber, fileSize.uint64Value > UInt64(maxBytes) {
                return (nil, .readFailed(reason: """
                    The snapshot exceeds its \(maxBytes)-byte read limit. Ask your agent on the Mac to run doctor.repair for icloud_bridge_state; Refresh \
                    only rereads the received copy.
                    """))
            }
        } catch {
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain && (failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError) {
                return (nil, nil)
            }
            return (nil, .readFailed(reason: error.localizedDescription))
        }
        let data: Data
        do { data = try coordinatedRead(url) }
        catch {
            return (nil, .readFailed(reason: error.localizedDescription))
        }
        if data.count > maxBytes {
            NSLog("[iCloudSync] skipping oversized snapshot %@ bytes=%d limit=%d", filename, data.count, maxBytes)
            return (nil, .readFailed(reason: """
                The snapshot exceeds its \(maxBytes)-byte read limit. Ask your agent on the Mac to run doctor.repair for icloud_bridge_state; Refresh only \
                rereads the received copy.
                """))
        }
        return (data, .fine)
    }

    nonisolated static func coordinatedRead(_ url: URL, options: NSFileCoordinator.ReadingOptions = []) throws -> Data {
        try VolumeIO.requireReadyForReading(url)
        var coordError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: url, options: options, error: &coordError
        ) { readURL in
            result = Result { try VolumeIO.contents(of: readURL) }
        }
        if let coordError { throw coordError }
        guard let result else { throw SyncError.persistence("File coordination returned no read result.") }
        return try result.get()
    }

    private nonisolated static func snapshotReadLimitBytes(named filename: String) -> Int {
        switch filename {
        case "knowledge_graph.json", "runs.json":
            return 8 * 1024 * 1024
        case "turn_summaries.json":
            return 512 * 1024
        default:
            return 4 * 1024 * 1024
        }
    }
}
