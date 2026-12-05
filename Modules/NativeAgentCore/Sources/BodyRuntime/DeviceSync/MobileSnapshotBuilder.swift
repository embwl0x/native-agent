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
// Blueprint: | `MobileSnapshotBuilder.swift` | Bounded mobile projection encoding and signed Desk Table drawings. |

/// Synchronous actor jobs serialize off-main snapshot CPU work; demand, fences and publication stay with the engine.
actor MobileSnapshotBuilder {
    static let shared = MobileSnapshotBuilder()

    private var statusEncodings: [NAMobileSnapshotGroup: (files: [String: Data], value: String)] = [:]
    private var statusReads: [NAMobileSnapshotGroup: (
        directory: URL, committed: [String: Data], stamps: [SnapshotTailOpLog.FileStamp?], value: String
    )] = [:]
    private var overviewEncoding: (input: WorkOverview, data: Data)?
    private var deskEncoding: (items: [DeskItem], evidence: [DeskExecutionEvidence], data: Data, included: Int)?
    private var deskReadingEncoding: (items: [DeskItem], data: Data, included: Int)?
    private var modelPreferencesEncoding: (input: ProviderRoutingSnapshot, data: Data)?
    private var facePageEncodings: [String: (revision: String?, snapshot: PartFaceSnapshot, key: Data, data: Data)] = [:]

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

    /// Health contains launch facts. The committed elapsed sample required by installed phones changes only with those facts.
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

    /// A producer compares with the committed phone copy, including across launches. Only its observation clocks are ignored for equality.
    func state<Value: Codable & Equatable & Sendable>(
        _ candidate: Value, storedAt url: URL, rebuilding: Bool = false,
        retainingClocks: @Sendable (inout Value, Value) -> Void,
        stamp: @Sendable (inout Value, Value?, Date) throws -> Void
    ) async throws -> Value {
        try await state(candidate, storedAt: url, rebuilding: rebuilding, clock: Value.self,
            retainingClocks: retainingClocks, stamp: stamp)
    }

    /// Reconstruction reads change clocks independently of the payload; ordinary unreadable copies fail their build.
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

    /// The one byte form every snapshot file is written in; every budget measures these bytes, not the encoder's.
    nonisolated static func wireBytes(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: [.sortedKeys])
    }

    func inbox(_ items: [InboxItemRecord]) throws -> (data: Data, included: Int) {
        try MobileInbox.data(from: items, encoder: TurnSummaryComputer.makeEncoder(), alreadyNewestFirst: true)
    }

    func desk(_ items: [DeskItem], evidence: [DeskExecutionEvidence]?) throws -> (data: Data, included: Int) {
        let evidence = evidence ?? []
        if let deskEncoding, deskEncoding.items == items, deskEncoding.evidence == evidence {
            return (deskEncoding.data, deskEncoding.included)
        }
        let encoded = try MobileDesk.data(from: items, evidence: evidence, encoder: TurnSummaryComputer.makeEncoder())
        deskEncoding = (items, evidence, encoded.data, encoded.included)
        return encoded
    }

    func deskReadingCopies(_ items: [DeskItem]) throws -> (data: Data, included: Int) {
        if let deskReadingEncoding, deskReadingEncoding.items == items {
            return (deskReadingEncoding.data, deskReadingEncoding.included)
        }
        let encoded = try MobileDeskReadingCopy.data(from: items, encoder: TurnSummaryComputer.makeEncoder())
        deskReadingEncoding = (items, encoded.data, encoded.included)
        return encoded
    }

    /// Whole pages share the phone's file budget; a page that cannot fit carries its own unavailable cause.
    func faces(_ snapshots: [String: PartFaceSnapshot], studio: MakeStudio) throws -> Data {
        let encoder = TurnSummaryComputer.makeEncoder()
        var nextEncodings: [String: (revision: String?, snapshot: PartFaceSnapshot, key: Data, data: Data)] = [:]
        nextEncodings.reserveCapacity(snapshots.count)
        var pages = try snapshots.map { id, snapshot -> (id: String, key: Data, snapshot: PartFaceSnapshot, data: Data) in
            let page = id == "desk" ? Self.withTableText(snapshot, text: nil) : snapshot
            if let cached = facePageEncodings[id],
               page.pageRevision != nil ? cached.revision == page.pageRevision : cached.snapshot == page {
                nextEncodings[id] = cached
                return (id: id, key: cached.key, snapshot: page, data: cached.data)
            }
            let key = try encoder.encode(id)
            let encoded = try encoder.encode(page)
            nextEncodings[id] = (page.pageRevision, page, key, encoded)
            return (id: id, key: key, snapshot: page, data: encoded)
        }.sorted { $0.id < $1.id }
        facePageEncodings = nextEncodings
        func file() -> Data {
            var data = Data("{".utf8)
            for page in pages {
                if data.count > 1 { data.append(contentsOf: ",".utf8) }
                data.append(page.key)
                data.append(contentsOf: ":".utf8)
                data.append(page.data)
            }
            data.append(contentsOf: "}".utf8)
            return data
        }
        var data = file()
        let maximumFileBytes = 4 * 1024 * 1024
        let largest = pages.sorted {
            $0.data.count == $1.data.count ? $0.id < $1.id : $0.data.count > $1.data.count
        }
        for page in largest where data.count > maximumFileBytes {
            let snapshot = page.snapshot
            let unavailable = PartFaceSnapshot(part: snapshot.part, version: snapshot.version, sourceEpoch: snapshot.sourceEpoch,
                status: .unavailable, face: nil, error: PartCallError(code: "face_budget_exceeded",
                    message: "This page needs \(page.data.count) bytes and doesn't fit with the other pages in the iPhone's 4 MiB page file. "
                        + "Open it on your Mac or reduce its page content."), owed: snapshot.owed)
            let replacement = try encoder.encode(unavailable)
            pages = pages.map { entry in
                entry.id == page.id ? (entry.id, entry.key, unavailable, replacement) : entry
            }
            data = file()
        }
        guard data.count <= maximumFileBytes else {
            throw DeviceSyncError.payloadTooLarge(actualBytes: data.count, maximumBytes: maximumFileBytes)
        }
        if let index = pages.firstIndex(where: { $0.id == "desk" }),
           pages[index].snapshot.status == .ready, let face = pages[index].snapshot.face,
           let block = face.sections.compactMap(\.block).first(where: Self.isTable),
           let revision = block.revision, let drawing = try Self.tableDrawing(revision, studio: studio) {
            pages[index].data = try encoder.encode(Self.withTableText(pages[index].snapshot, text: drawing))
            let drawn = file()
            if drawn.count <= maximumFileBytes {
                do {
                    let wire = try Self.wireBytes(drawn)
                    _ = try encodeStatus(group: .faces, files: ["faces.json": wire])
                    return wire
                } catch DeviceSyncError.payloadTooLarge { }
            }
        }
        let wire = try Self.wireBytes(data)
        _ = try encodeStatus(group: .faces, files: ["faces.json": wire])
        return wire
    }

    private static func isTable(_ block: PartFace.Block) -> Bool {
        block.kind == "leaf" && block.leaf == BoardDocument.type
            && block.ref == BoardDocument.tableRef && block.key == "piece:" + BoardDocument.tableRef
    }

    private static func withTableText(_ snapshot: PartFaceSnapshot, text: String?) -> PartFaceSnapshot {
        guard snapshot.status == .ready, var face = snapshot.face else { return snapshot }
        let leaves = face.sections.indices.filter { face.sections[$0].block.map(Self.isTable) == true }
        guard let first = leaves.first else { return snapshot }
        for index in leaves {
            face.sections[index].block?.text = index == first ? text : nil
        }
        return PartFaceSnapshot(part: snapshot.part, version: snapshot.version, sourceEpoch: snapshot.sourceEpoch,
            status: snapshot.status, face: face, error: snapshot.error, owed: snapshot.owed, levers: snapshot.levers,
            keyLevers: snapshot.keyLevers, pageRevision: snapshot.pageRevision)
    }

    private static func tableDrawing(_ revision: String, studio: MakeStudio) throws -> String? {
        guard let number = Int(revision), number >= 0 else { return nil }
        let ref = BoardDocument.tableRef
        let board: BoardDocument
        if number == 0 { board = BoardDocument() }
        else {
            guard let meta = try? studio.readMeta(ref), let version = meta.versions.first(where: { $0.n == number }),
                  let retained = try? studio.board(ref, version) else { return nil }
            board = retained
        }
        let words: Set<String> = ["id", "type", "text", "color", "kind", "size", "from", "to", "fromSide", "toSide", "label", "stroke"]
        let numbers: Set<String> = ["x", "y", "w", "h", "width"]
        let elements = board.elements.map { element in
            var fields: [String: PartFace.Value] = [:]
            for (key, value) in element.fields {
                if words.contains(key), case .string(let text) = value {
                    fields[key] = .string(NativeAppSecretRedactor.redactText(text))
                } else if numbers.contains(key), value.doubleValue != nil {
                    fields[key] = value
                } else if key == "crossed", case .bool = value {
                    fields[key] = value
                }
            }
            if element.type == "stroke" { fields["points"] = .array(element.numbers.map(PartFace.Value.double)) }
            return PartFace.Value.object(fields)
        }
        let drawing = PartFace.Value.object(["board": .int(1), "elements": .array(elements)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(drawing), as: UTF8.self)
    }

    func chatWithinStatusBudget(_ snapshots: [ChatTranscriptSnapshot]) throws -> Data {
        func join(_ slices: ArraySlice<Data>) -> Data {
            var out = Data("[".utf8)
            for (offset, slice) in slices.enumerated() {
                if offset > 0 { out.append(contentsOf: ",".utf8) }
                out.append(slice)
            }
            out.append(contentsOf: "]".utf8)
            return out
        }
        func encodeSlices(_ rows: [ChatTranscriptSnapshot]) throws -> [Data] {
            try rows.map { try Self.wireBytes(encode($0)) }
        }
        func check(_ slices: ArraySlice<Data>) throws -> Data {
            let data = join(slices)
            _ = try encodeStatus(group: .chat, files: ["chat_transcripts.json": data])
            return data
        }
        let fullSlices = try encodeSlices(snapshots)
        // Apply preview reduction against the compressed envelope budget before dropping sessions.
        do {
            return try check(fullSlices[...])
        } catch DeviceSyncError.payloadTooLarge {
        } catch {
            return join(fullSlices[...])
        }
        let strippedSlices = try encodeSlices(snapshots.map { $0.omittingAttachmentPreviews() })
        var count = strippedSlices.count
        while count > 0 {
            do {
                return try check(strippedSlices.prefix(count))
            } catch DeviceSyncError.payloadTooLarge {
                count -= 1
            } catch {
                // Other codec failures remain publication errors; they cannot justify dropping history.
                return join(strippedSlices.prefix(count))
            }
        }
        return Data("[]".utf8)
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
                // Missing is optional; unreadable must fail and retain retry demand.
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                files[filename] = try VolumeIO.contents(of: url)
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
