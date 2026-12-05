import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SessionIdentityLedger.swift` | Retained session identity evidence, source flapping and diagnostics |

/// Read-only mint counts and source-flapping diagnostics take no lock and share the writer's payload contract. Diagnostic reads never throw; decoded evidence
/// is counted and unreadable coverage stays explicit.
public enum SessionIdentityLedger {
    public struct MintTally: Sendable, Equatable {
        public let mintedByMintSite: [String: Int]
        public let totalRows: Int
        public let unreadable: Int
        public let readIssue: String?

        public var totalMinted: Int { mintedByMintSite.values.reduce(0, +) }

        public init(mintedByMintSite: [String: Int], totalRows: Int,
                    unreadable: Int = 0, readIssue: String? = nil) {
            self.mintedByMintSite = mintedByMintSite
            self.totalRows = totalRows
            self.unreadable = unreadable
            self.readIssue = readIssue
        }
    }

    public static func mintTally(
        dataRoot: URL,
        now: Date = Date(),
        window: TimeInterval = 24 * 60 * 60
    ) async -> MintTally {
        let cutoff = now.addingTimeInterval(-window)
        do {
            let read = try await TurnTracePersistLane(dataRootOverride: dataRoot)
                .events(.init(kinds: [SessionIdentityTrace.kind], from: cutoff, through: now))
            var minted: [String: Int] = [:]
            var total = 0
            var unreadable = read.unreadable
            for event in read.events {
                guard case .object(let payload) = event.payload,
                      payload["schema"] == .string(SessionIdentityTrace.schema),
                      case .string(let resolvedBy)? = payload["resolvedBy"],
                      SessionIdentityTrace.Resolution(rawValue: resolvedBy) != nil,
                      case .string(let site)? = payload["mintSite"],
                      SessionIdentityTrace.MintSite(rawValue: site) != nil else {
                    unreadable += 1
                    continue
                }
                total += 1
                if resolvedBy == SessionIdentityTrace.Resolution.minted.rawValue { minted[site, default: 0] += 1 }
            }
            return MintTally(mintedByMintSite: minted, totalRows: total, unreadable: unreadable)
        } catch {
            return MintTally(mintedByMintSite: [:], totalRows: 0, readIssue: error.localizedDescription)
        }
    }

    public struct FlappingReport: Sendable, Equatable {
        public let indexReadable: Bool
        public let hotSessionCount: Int
        public let disagreeingSessionIds: [String]
        /// Multiple transcript sources can reflect valid continuation on another surface.
        public let mixedSourceSessionCount: Int
        public let continuedElsewhereSessionCount: Int
        /// Report skipped coverage so zero measured disagreements cannot imply a clean scan.
        public let unreadableSessionCount: Int
        /// Sessions without a retained creation row are unmeasured, never evidence of a defect.
        public let creationUnmeasuredSessionCount: Int

        public var disagreeingSessionCount: Int { disagreeingSessionIds.count }

        public init(
            hotSessionCount: Int,
            disagreeingSessionIds: [String],
            mixedSourceSessionCount: Int,
            unreadableSessionCount: Int,
            continuedElsewhereSessionCount: Int = 0,
            creationUnmeasuredSessionCount: Int = 0,
            indexReadable: Bool = true
        ) {
            self.indexReadable = indexReadable
            self.hotSessionCount = hotSessionCount
            self.disagreeingSessionIds = disagreeingSessionIds
            self.mixedSourceSessionCount = mixedSourceSessionCount
            self.unreadableSessionCount = unreadableSessionCount
            self.continuedElsewhereSessionCount = continuedElsewhereSessionCount
            self.creationUnmeasuredSessionCount = creationUnmeasuredSessionCount
        }
    }

    /// Bound each transcript read so health checks cannot scan unbounded hot history.
    static let maximumTranscriptBytes = 16 * 1024 * 1024
    /// Bound aggregate IO across the whole diagnostic pass.
    static let maximumTotalScanBytes = 128 * 1024 * 1024

    private struct FileSummary: Sendable {
        var stamp: SnapshotTailOpLog.FileStamp
        var offset: UInt64
        var boundary: Data
        var byteCount: Int
        var creationSource: String?
        var creationRowAt: Date?
        var tally: [String: Int]
    }

    private struct SummaryCache: Sendable {
        var entries: [String: FileSummary] = [:]
        var order: [String] = []
    }

    private static let summaryCache = Mutex(SummaryCache())
    private static let maxCachedSummaries = 256

    public static func flappingReport(dataRoot: URL) -> FlappingReport {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        let unreadableIndex = FlappingReport(
            hotSessionCount: 0,
            disagreeingSessionIds: [],
            mixedSourceSessionCount: 0,
            unreadableSessionCount: 0,
            indexReadable: false
        )
        let rows: [ChatSession]
        do {
            let snapshot = try ChatSessionIndexFile.snapshot(at: sessionsPath)
            guard snapshot.stamp != .absent else { return unreadableIndex }
            rows = try snapshot.sessions()
        } catch {
            return unreadableIndex
        }

        var hot = 0
        var disagreeing: [String] = []
        var mixed = 0
        var continuedElsewhere = 0
        var unreadable = 0
        var scanned = 0
        var creationUnmeasured = 0
        var indexReadable = true

        for row in rows {
            let id = row.id
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                indexReadable = false
                continue
            }
            if row.archived == true { continue }
            hot += 1
            let indexSource = row.source.map(ChatThreadKind.normalizedSource) ?? ""
            // A first surviving surface row newer than index creation cannot prove the conversation's original source.
            let indexCreatedAt = TurnTraceEvent.parseISO8601(row.createdAt.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
                unreadable += 1
                continue
            }
            let transcript = DataRootPaths.chatDirectory(in: dataRoot)
                .appendingPathComponent("messages", isDirectory: true)
                .appendingPathComponent("\(safeId).jsonl")
            let stamp = SnapshotTailOpLog.fileStamp(transcript)
            // Only confirmed absence or measured zero is empty; unreadable metadata remains unmeasured, never a clean diagnostic.
            if stamp == .absent {
                if (row.messageCount ?? 0) <= 0 { continue }
                unreadable += 1
                continue
            }
            guard let stamp, case .present(let dev, let ino, let size64, _, _, _, _) = stamp else {
                unreadable += 1
                continue
            }
            if size64 == 0, (row.messageCount ?? 0) <= 0 { continue }
            guard scanned < maximumTotalScanBytes,
                  size64 > 0,
                  size64 <= Int64(maximumTranscriptBytes),
                  let size = Int(exactly: size64) else {
                unreadable += 1
                continue
            }
            guard let summary = readFileSummary(transcript, stamp: stamp, dev: dev, ino: ino, size: size, fold: { value, tally, creationSource, creationRowAt in
                guard case .object(let record) = value,
                      case .string(let source)? = record["source"] else { return }
                // Only surface-authored rows establish session source; system rows do not.
                if case .string(let role)? = record["role"],
                   role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "system" {
                    return
                }
                let normalized = ChatThreadKind.normalizedSource(source)
                if creationSource == nil {
                    creationSource = normalized
                    if case .string(let stamp)? = record["createdAt"] {
                        creationRowAt = TurnTraceEvent.parseISO8601(stamp.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                tally[normalized, default: 0] += 1
            }) else {
                unreadable += 1
                continue
            }
            scanned += summary.byteCount
            guard let majority = summary.tally.max(by: { lhs, rhs in
                // Break count ties by name so dictionary order cannot change the report.
                lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
            })?.key, let creationSource = summary.creationSource else {
                unreadable += 1
                continue
            }
            if summary.tally.count > 1 { mixed += 1 }
            let firstRowPostdatesCreation: Bool = {
                guard let indexCreatedAt, let creationRowAt = summary.creationRowAt else { return false }
                return creationRowAt.timeIntervalSince(indexCreatedAt) > creationRowSkewSeconds
            }()
            if firstRowPostdatesCreation {
                creationUnmeasured += 1
                continue
            }
            // Continuation elsewhere is valid; only index/creation source disagreement is a defect.
            if majority != creationSource { continuedElsewhere += 1 }
            if !indexSource.isEmpty, indexSource != creationSource {
                disagreeing.append(id)
            }
        }

        return FlappingReport(
            hotSessionCount: hot,
            disagreeingSessionIds: disagreeing,
            mixedSourceSessionCount: mixed,
            unreadableSessionCount: unreadable,
            continuedElsewhereSessionCount: continuedElsewhere,
            creationUnmeasuredSessionCount: creationUnmeasured,
            indexReadable: indexReadable
        )
    }

    private static func readFileSummary(
        _ transcript: URL,
        stamp: SnapshotTailOpLog.FileStamp,
        dev: Int32,
        ino: UInt64,
        size: Int,
        fold: (JSONValue, inout [String: Int], inout String?, inout Date?) -> Void
    ) -> (byteCount: Int, creationSource: String?, creationRowAt: Date?, tally: [String: Int])? {
        let key = transcript.standardizedFileURL.path
        let cached = summaryCache.withLock { $0.entries[key] }
        if let cached, cached.stamp == stamp {
            return (cached.byteCount, cached.creationSource, cached.creationRowAt, cached.tally)
        }
        if let cached,
           case .present(let oldDev, let oldIno, _, _, _, _, _) = cached.stamp,
           oldDev == dev, oldIno == ino,
           cached.offset > 0, cached.offset < UInt64(size),
           cached.boundary.count <= Int(cached.offset),
           let delta = readAppendedBytes(transcript, from: cached.offset, boundary: cached.boundary, expectedTotalSize: size) {
            do { _ = try UTF8Span(validating: delta.span) } catch { return nil }
            var tally = cached.tally
            var creationSource = cached.creationSource
            var creationRowAt = cached.creationRowAt
            foldBytes(delta, tally: &tally, creationSource: &creationSource, creationRowAt: &creationRowAt, fold: fold)
            if SnapshotTailOpLog.fileStamp(transcript) == stamp, delta.last == 0x0A {
                storeSummary(FileSummary(stamp: stamp, offset: UInt64(size), boundary: tailBoundary(in: delta),
                    byteCount: size, creationSource: creationSource, creationRowAt: creationRowAt, tally: tally), for: key)
            }
            return (size, creationSource, creationRowAt, tally)
        }
        if let warmRows = ContactThread.cachedRows(at: transcript, stamp: stamp) {
            var tally: [String: Int] = [:]
            var creationSource: String?
            var creationRowAt: Date?
            for value in warmRows {
                fold(value, &tally, &creationSource, &creationRowAt)
            }
            if SnapshotTailOpLog.fileStamp(transcript) == stamp {
                storeSummary(FileSummary(stamp: stamp, offset: 0, boundary: Data(), byteCount: size,
                    creationSource: creationSource, creationRowAt: creationRowAt, tally: tally), for: key)
            }
            return (size, creationSource, creationRowAt, tally)
        }
        let data: Data
        do { data = try Data(contentsOf: transcript) } catch { return nil }
        do { _ = try UTF8Span(validating: data.span) } catch { return nil }
        var tally: [String: Int] = [:]
        var creationSource: String?
        var creationRowAt: Date?
        foldBytes(data, tally: &tally, creationSource: &creationSource, creationRowAt: &creationRowAt, fold: fold)
        if SnapshotTailOpLog.fileStamp(transcript) == stamp, data.count == size {
            let offset: UInt64 = data.last == 0x0A ? UInt64(data.count) : 0
            let boundary = offset > 0 ? tailBoundary(in: data) : Data()
            storeSummary(FileSummary(stamp: stamp, offset: offset, boundary: boundary, byteCount: data.count,
                creationSource: creationSource, creationRowAt: creationRowAt, tally: tally), for: key)
        }
        return (data.count, creationSource, creationRowAt, tally)
    }

    private static func readAppendedBytes(_ path: URL, from offset: UInt64, boundary: Data, expectedTotalSize: Int) -> Data? {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: path) } catch { return nil }
        defer { do { try handle.close() } catch {} }
        do {
            guard let check = try ContactThread.read(handle, from: offset - UInt64(boundary.count), bytes: boundary.count),
                  check == boundary else { return nil }
            let count = expectedTotalSize - Int(offset)
            guard count > 0, let tail = try ContactThread.read(handle, from: offset, bytes: count),
                  tail.count == count else { return nil }
            return tail
        } catch {
            return nil
        }
    }

    private static func foldBytes(
        _ data: Data,
        tally: inout [String: Int],
        creationSource: inout String?,
        creationRowAt: inout Date?,
        fold: (JSONValue, inout [String: Int], inout String?, inout Date?) -> Void
    ) {
        let raw = data.bytes
        let count = raw.byteCount
        var start = 0
        var index = 0
        while index <= count {
            if index == count || raw[index] == 0x0A {
                if start < index {
                    let value: JSONValue
                    do { value = try JSONValue.parseUTF8(raw.extracting(start..<index)) }
                    catch {
                        start = index + 1
                        index += 1
                        continue
                    }
                    fold(value, &tally, &creationSource, &creationRowAt)
                }
                start = index + 1
            }
            index += 1
        }
    }

    private static func tailBoundary(in data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let preceding = data.dropLast()
        if let newline = preceding.lastIndex(of: 0x0A) {
            return Data(data[data.index(after: newline)...])
        }
        return data
    }

    private static func storeSummary(_ entry: FileSummary, for key: String) {
        summaryCache.withLock { state in
            if state.entries.updateValue(entry, forKey: key) != nil {
                state.order.removeAll { $0 == key }
            }
            state.order.append(key)
            if state.entries.count > maxCachedSummaries {
                let oldest = state.order.removeFirst()
                state.entries.removeValue(forKey: oldest)
            }
        }
    }

    /// Allow a few seconds between independent writers; a later retained row cannot credibly establish the creation source.
    static let creationRowSkewSeconds: TimeInterval = 120

}
