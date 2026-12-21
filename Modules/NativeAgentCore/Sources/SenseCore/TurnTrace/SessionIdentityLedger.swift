import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SessionIdentityLedger.swift` | Retained session identity evidence and source diagnostics from checked transcript rows shared by exact revision |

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
        public enum IndexStatus: Sendable, Equatable { case absent, readable, unreadable }
        public let indexStatus: IndexStatus
        public let hotSessionCount: Int
        public let disagreeingSessionIds: [String]
        public let mixedSourceSessionCount: Int
        public let continuedElsewhereSessionCount: Int
        public let unreadableSessionCount: Int
        public let creationUnmeasuredSessionCount: Int

        public var disagreeingSessionCount: Int { disagreeingSessionIds.count }

        public init(
            hotSessionCount: Int,
            disagreeingSessionIds: [String],
            mixedSourceSessionCount: Int,
            unreadableSessionCount: Int,
            continuedElsewhereSessionCount: Int = 0,
            creationUnmeasuredSessionCount: Int = 0,
            indexStatus: IndexStatus = .readable
        ) {
            self.indexStatus = indexStatus
            self.hotSessionCount = hotSessionCount
            self.disagreeingSessionIds = disagreeingSessionIds
            self.mixedSourceSessionCount = mixedSourceSessionCount
            self.unreadableSessionCount = unreadableSessionCount
            self.continuedElsewhereSessionCount = continuedElsewhereSessionCount
            self.creationUnmeasuredSessionCount = creationUnmeasuredSessionCount
        }
    }

    static let maximumTranscriptBytes = 16 * 1024 * 1024
    static let maximumTotalScanBytes = 128 * 1024 * 1024

    package struct FileSummary: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        private(set) var creationSource: String?
        private(set) var creationRowAt: Date?
        private(set) var tally: [String: Int] = [:]

        package init(stamp: SnapshotTailOpLog.FileStamp) {
            self.stamp = stamp
        }

        package mutating func observe(_ value: JSONValue) {
            guard case .object(let record) = value,
                  case .string(let source)? = record["source"] else { return }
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
        }
    }

    private struct SummaryCache: Sendable {
        var entries: [String: FileSummary] = [:]
        var order: [String] = []
    }

    private static let summaryCache = Mutex(SummaryCache())
    private static let maxCachedSummaries = 256

    public static func flappingReport(dataRoot: URL) async -> FlappingReport {
        await flappingReport(dataRoot: dataRoot, paired: false) { _ in nil }
    }

    package static func flappingReport(
        dataRoot: URL, paired: Bool,
        inspection: @Sendable (String) -> (stamp: SnapshotTailOpLog.FileStamp, identity: FileSummary?)?
    ) async -> FlappingReport {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        func unscanned(_ status: FlappingReport.IndexStatus) -> FlappingReport {
            FlappingReport(hotSessionCount: 0, disagreeingSessionIds: [], mixedSourceSessionCount: 0,
                           unreadableSessionCount: 0, indexStatus: status)
        }
        let rows: [ChatSession]
        do {
            let snapshot = try ChatSessionIndexFile.snapshot(at: sessionsPath)
            guard snapshot.stamp != .absent else { return unscanned(.absent) }
            rows = try snapshot.sessions()
        } catch {
            return unscanned(.unreadable)
        }

        var hot = 0
        var disagreeing: [String] = []
        var mixed = 0
        var continuedElsewhere = 0
        var unreadable = 0
        var scanned = 0
        var creationUnmeasured = 0
        var indexReadable = true

        sessions: for row in rows {
            let id = row.id
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                indexReadable = false
                continue
            }
            if row.archived == true { continue }
            hot += 1
            let indexSource = row.source.map(ChatThreadKind.normalizedSource) ?? ""
            let indexCreatedAt = TurnTraceEvent.parseISO8601(row.createdAt.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
                unreadable += 1
                continue
            }
            let transcript = DataRootPaths.chatDirectory(in: dataRoot)
                .appendingPathComponent("messages", isDirectory: true)
                .appendingPathComponent("\(safeId).jsonl")
            let key = transcript.standardizedFileURL.path
            let inspected = inspection(key)
            let stamp = inspected == nil ? SnapshotTailOpLog.fileStamp(transcript) : ContactThread.regularFileRevision(at: transcript)
            if paired, let inspected, inspected.stamp != stamp {
                unreadable += 1
                continue
            }
            if stamp == .absent {
                if (row.messageCount ?? 0) <= 0 { continue }
                unreadable += 1
                continue
            }
            guard let stamp, case .present(_, _, let size64, _, _, _, _) = stamp else {
                unreadable += 1
                continue
            }
            if size64 == 0, (row.messageCount ?? 0) <= 0 { continue }
            guard size64 > 0 else {
                unreadable += 1
                continue
            }
            let summary: FileSummary
            if let inspected, inspected.stamp == stamp {
                guard let identity = inspected.identity, identity.stamp == stamp else {
                    unreadable += 1
                    continue
                }
                summary = identity
            } else if paired {
                unreadable += 1
                continue
            } else if let cached = summaryCache.withLock({ $0.entries[key] }), cached.stamp == stamp {
                summary = cached
            } else {
                guard size64 <= Int64(maximumTranscriptBytes),
                      let size = Int(exactly: size64), size <= maximumTotalScanBytes - scanned else {
                    unreadable += 1
                    continue
                }
                scanned += size
                guard let values = try? await ContactThread.readCheckedRows(at: transcript, matching: stamp) else {
                    unreadable += 1
                    continue
                }
                var entry = FileSummary(stamp: stamp)
                for value in values {
                    guard case .object(let row) = value, ContactThread.Line.isSavedMessage(row) else {
                        unreadable += 1
                        continue sessions
                    }
                    entry.observe(value)
                }
                storeSummary(entry, for: transcript)
                summary = entry
            }
            guard let majority = summary.tally.max(by: { lhs, rhs in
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
            indexStatus: indexReadable ? .readable : .unreadable
        )
    }

    private static func storeSummary(_ entry: FileSummary, for transcript: URL) {
        let key = transcript.standardizedFileURL.path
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

    static let creationRowSkewSeconds: TimeInterval = 120

}
