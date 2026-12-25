import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import MindCore
import MacNerves
import DeskCore
import SenseCore
import ProviderRouting
import CommonCrypto
import AppKit
// Blueprint: | `MobileSnapshotBuilder.swift` | Bounded mobile projection encoding. |

actor MobileSnapshotBuilder {
    static let shared = MobileSnapshotBuilder()

    private var statusEncodings: [NAMobileSnapshotGroup: (files: [String: Data], value: String)] = [:]
    private var statusReads: [NAMobileSnapshotGroup: (
        directory: URL, committed: [String: Data], stamps: [SnapshotTailOpLog.FileStamp?], value: String
    )] = [:]
    private var overviewEncoding: (input: WorkOverview, data: Data)?
    private var modelPreferencesEncoding: (input: ProviderRoutingSnapshot, data: Data)?

    struct CapturedClock: Decodable, Sendable {
        let capturedAt: String
    }

    struct GeneratedClock: Decodable, Sendable {
        let generatedAt: Date
    }

    func build<Value: Sendable>(_ operation: @Sendable () throws -> Value) rethrows -> Value {
        try operation()
    }

    func encode<Value: Encodable & Sendable>(_ value: Value) throws -> Data {
        try TurnSummaryComputer.makeEncoder().encode(value)
    }

    func encodeOverview(_ value: WorkOverview) -> SnapshotGroupBuild {
        if let overviewEncoding, overviewEncoding.input == value { return .built(overviewEncoding.data) }
        do {
            let data = try encode(value)
            overviewEncoding = (value, data)
            return .built(data)
        } catch { return .skipped("encoding failed: \(error.localizedDescription)") }
    }

    func modelPreferences(_ routing: ProviderRoutingSnapshot) throws -> Data {
        if let modelPreferencesEncoding, modelPreferencesEncoding.input == routing { return modelPreferencesEncoding.data }
        let rows = iCloudBridge.providerSurfaceSelections(from: routing).mapValues { selection in
            var row = ["model": selection.model]
            if let provider = selection.providerID { row["providerId"] = provider }
            if let effort = selection.reasoningEffort { row["reasoningEffort"] = effort }
            if let tier = selection.serviceTier, !tier.isEmpty { row["serviceTier"] = tier }
            return row
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try MacSyncEngine.revisionedSnapshotData(encoder.encode(rows), revision: routing.revision)
        modelPreferencesEncoding = (routing, data)
        return data
    }

    func health(_ health: RuntimeHealth, storedAt url: URL, rebuilding: Bool) async throws -> Data {
        let data = try TurnSummaryComputer.makeEncoder().encode(health)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let candidate = try decoder.decode(RuntimeHealth.self, from: data)
        let stored: Data? = try await VolumeIO.run {
            if rebuilding { return nil }
            do { return try VolumeIO.contents(of: url) }
            catch { if MacSyncEngine.isNoSuchFileError(error) { return nil }; throw error }
        }
        if let stored {
            let previous = try decoder.decode(RuntimeHealth.self, from: stored)
            if candidate == previous, case .object(let fields) = try JSONValue.parse(stored), fields["launchedAt"] != nil {
                return stored
            }
        }
        return data
    }

    func state<Value: Codable & Equatable & Sendable>(
        _ candidate: Value, storedAt url: URL, rebuilding: Bool = false,
        retainingClocks: @Sendable (inout Value, Value) -> Void,
        stamp: @Sendable (inout Value, Value?, Date) throws -> Void
    ) async throws -> Value {
        try await state(candidate, storedAt: url, rebuilding: rebuilding, clock: Value.self,
            retainingClocks: retainingClocks, stamp: stamp)
    }

    func state<Value: Codable & Equatable & Sendable, Clock: Decodable & Sendable>(
        _ candidate: Value, storedAt url: URL, rebuilding: Bool = false, clock: Clock.Type,
        retainingClocks: @Sendable (inout Value, Value) -> Void,
        stamp: @Sendable (inout Value, Clock?, Date) throws -> Void
    ) async throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let candidate = try decoder.decode(Value.self, from: TurnSummaryComputer.makeEncoder().encode(candidate))
        let stored: (value: Value?, clock: Clock?) = try await VolumeIO.run {
            let data: Data
            do { data = try VolumeIO.contents(of: url) }
            catch {
                if rebuilding || MacSyncEngine.isNoSuchFileError(error) { return (nil, nil) }
                throw error
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let storedClock: Clock?
            do { storedClock = try decoder.decode(clock, from: data) }
            catch {
                if !rebuilding { throw error }
                storedClock = nil
            }
            do {
                return (try decoder.decode(Value.self, from: data), storedClock)
            } catch {
                if rebuilding { return (nil, storedClock) }
                throw error
            }
        }
        if let previous = stored.value {
            var comparison = candidate
            retainingClocks(&comparison, previous)
            if comparison == previous { return previous }
        }
        var value = candidate
        try stamp(&value, stored.clock, Date())
        return value
    }

    nonisolated static func wireBytes(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: [.sortedKeys])
    }

    func inbox(_ items: [InboxItemRecord]) throws -> (data: Data, included: Int) {
        try MobileInbox.data(from: items, encoder: TurnSummaryComputer.makeEncoder())
    }

    private func encodeStatus(group: NAMobileSnapshotGroup, files: [String: Data]) throws -> String {
        if let previous = statusEncodings[group], previous.files == files { return previous.value }
        let value = try NAMobileSnapshotStatusCodec.encode(group: group, files: files)
        statusEncodings[group] = (files, value)
        return value
    }

    func status(group: NAMobileSnapshotGroup, directory: URL, committed: [String: Data]) async throws -> String? {
        let committed = committed.filter { group.filenames.contains($0.key) }
        let paths = group.filenames.filter { committed[$0] == nil }.map { ($0, directory.appendingPathComponent($0)) }
        let previous = statusReads[group]
        let (files, stamps) = try await VolumeIO.run { () -> ([String: Data]?, [SnapshotTailOpLog.FileStamp?]?) in
            let stamps = paths.map { SnapshotTailOpLog.fileStamp($0.1) }
            if let previous, previous.directory == directory, previous.committed == committed, previous.stamps == stamps {
                return (nil, nil)
            }
            var files = committed
            for (filename, url) in paths {
                do { files[filename] = try VolumeIO.contents(of: url) }
                catch where MacSyncEngine.isNoSuchFileError(error) { continue }
            }
            let stable = stamps.allSatisfy { $0 != nil } && stamps == paths.map { SnapshotTailOpLog.fileStamp($0.1) }
            return (files, stable ? stamps : nil)
        }
        guard let files else { return previous?.value }
        guard !files.isEmpty else { return nil }
        let value = try encodeStatus(group: group, files: files)
        if let stamps { statusReads[group] = (directory, committed, stamps, value) }
        return value
    }
}
