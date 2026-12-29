import Foundation
import Darwin
import Synchronization

// Blueprint: | `SnapshotTailOpLog.swift` | `SnapshotTailOpLog`: shared base-plus-tail replay, feed integrity and bounded compaction bookkeeping |

public enum SnapshotTailOpLog {

    public enum FileStamp: Sendable, Hashable {
        case absent
        case present(device: Int32, inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int,
                     changeSeconds: Int, changeNanoseconds: Int)

        public init(_ info: stat) {
            self = .present(
                device: info.st_dev,
                inode: info.st_ino,
                size: Int64(info.st_size),
                seconds: info.st_mtimespec.tv_sec,
                nanoseconds: info.st_mtimespec.tv_nsec,
                changeSeconds: info.st_ctimespec.tv_sec,
                changeNanoseconds: info.st_ctimespec.tv_nsec
            )
        }

        package var print: String? {
            guard case let .present(device, inode, size, seconds, nanoseconds, changeSeconds, changeNanoseconds) = self else { return nil }
            return "\(device):\(inode):\(size):\(seconds).\(nanoseconds):\(changeSeconds).\(changeNanoseconds)"
        }
    }

    public static func fileStamp(_ url: URL) -> FileStamp? { fileStamp(path: url.path) }

    package static func fileStamp(path: String) -> FileStamp? {
        var info = stat()
        if unsafe stat(path, &info) == 0 {
            return FileStamp(info)
        }
        return errno == ENOENT ? .absent : nil
    }

    public struct OpLogIntegrity: Sendable, Equatable {
        public var malformedLineCount: Int
        public var undecodableRowCount: Int
        public var trailingPartialLine: Bool
        public var physicalRowCount: Int

        public init(
            malformedLineCount: Int = 0,
            undecodableRowCount: Int = 0,
            trailingPartialLine: Bool = false,
            physicalRowCount: Int = 0
        ) {
            self.malformedLineCount = malformedLineCount
            self.undecodableRowCount = undecodableRowCount
            self.trailingPartialLine = trailingPartialLine
            self.physicalRowCount = physicalRowCount
        }

        public static let clean = OpLogIntegrity()

        public var unusableRowCount: Int { malformedLineCount + undecodableRowCount }

        public var isClean: Bool { unusableRowCount == 0 }

        public func feedRowCount(decodedCount: Int) -> Int {
            max(decodedCount, physicalRowCount)
        }

        public func appendingRows(_ count: Int) -> OpLogIntegrity {
            var next = self
            next.physicalRowCount += count
            return next
        }

        public var summary: String {
            "malformedLines=\(malformedLineCount) undecodableRows=\(undecodableRowCount) trailingPartial=\(trailingPartialLine)"
        }
    }

    public struct OpLogHealth: Sendable, Equatable {
        public enum Status: String, Sendable, Equatable {
            case ok
            case warn
            case unread
        }

        public let feed: String
        public let path: URL
        public let physicalRowCount: Int
        public let byteCount: Int
        public let compactionThreshold: Int
        public let integrity: OpLogIntegrity

        public init(
            feed: String,
            path: URL,
            physicalRowCount: Int,
            byteCount: Int,
            compactionThreshold: Int,
            integrity: OpLogIntegrity
        ) {
            self.feed = feed
            self.path = path
            self.physicalRowCount = physicalRowCount
            self.byteCount = byteCount
            self.compactionThreshold = compactionThreshold
            self.integrity = integrity
        }

        public static let growthWarnMultiple = 4

        public var status: Status {
            if !integrity.isClean { return .unread }
            if physicalRowCount >= compactionThreshold * Self.growthWarnMultiple { return .warn }
            if integrity.trailingPartialLine { return .warn }
            return .ok
        }

        public var detailLine: String {
            let kib = (byteCount + 1023) / 1024
            switch status {
            case .ok:
                return "\(feed): ok — \(physicalRowCount) row(s), \(kib) KiB"
            case .warn:
                var warnings: [String] = []
                if physicalRowCount >= compactionThreshold * Self.growthWarnMultiple {
                    warnings.append("at least \(Self.growthWarnMultiple)× the \(compactionThreshold)-row compaction threshold")
                }
                if integrity.trailingPartialLine {
                    warnings.append("last line torn — an append may be in flight")
                }
                return "\(feed): \(physicalRowCount) row(s), \(kib) KiB — "
                    + warnings.joined(separator: "; ")
            case .unread:
                return "\(feed): \(integrity.unusableRowCount) of \(physicalRowCount) row(s) can't be read by this version "
                    + "(\(integrity.summary)). They stay in the journal, and every other row is read."
            }
        }

        public static func fileSize(_ path: URL) throws -> Int {
            let attrs: [FileAttributeKey: Any]
            do { attrs = try FileManager.default.attributesOfItem(atPath: path.path) }
            catch CocoaError.fileReadNoSuchFile { return 0 }
            guard let bytes = attrs[.size] as? NSNumber else {
                throw PersistenceCoreError.ioFailure("File size is unavailable at \(path.path). Repair access before grading feed health.")
            }
            return bytes.intValue
        }
    }

    private static let loggedIntegritySignatures = Mutex<Set<String>>([])
    private static let integrityLogMemoCap = 256

    private static func claimLogSlot(_ signature: String) -> Bool {
        loggedIntegritySignatures.withLock {
            if $0.count >= integrityLogMemoCap { $0.removeAll(keepingCapacity: true) }
            return $0.insert(signature).inserted
        }
    }

    public static func noteIntegrity(_ integrity: OpLogIntegrity, feed: String, path: URL) {
        guard !integrity.isClean || integrity.trailingPartialLine else { return }
        guard claimLogSlot("\(feed)|\(path.path)|\(integrity.summary)") else { return }
        let severity = integrity.isClean ? "note" : "WARNING"
        FileHandle.standardError.write(Data(
            "\(feed): \(severity) op-log rows not read at \(path.path) — \(integrity.summary)\n".utf8
        ))
    }

    @concurrent public static func commitCompaction(
        baseJSON: JSONValue,
        tailRows: [JSONValue],
        basePath: URL,
        opsPath: URL
    ) async throws {
        let baseData = try baseJSON.serializedData(pretty: true)
        let tailData = try DurableFiles.serializeJSONL(tailRows)
        try await DurableFiles.writeDataAtomicDurableAsync(baseData, to: basePath)
        try await DurableFiles.writeDataAtomicDurableAsync(tailData, to: opsPath)
    }
}

package final class StampedMemo<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private typealias Stamps = [SnapshotTailOpLog.FileStamp?]

    private let capacity: Int
    private let cache = Mutex((entries: [Key: (stamps: Stamps, value: Value)](), oldestFirst: [Key]()))

    package init(capacity: Int) {
        self.capacity = capacity
    }

    package func value(for key: Key, stamps: () -> [SnapshotTailOpLog.FileStamp?],
                       compute: () throws -> Value) rethrows -> Value {
        let before = stamps()
        guard before.allSatisfy({ $0 != nil && $0 != .absent }) else { return try compute() }
        if let hit = cache.withLock({ $0.entries[key] }), hit.stamps == before { return hit.value }

        let value = try compute()
        if stamps() == before { keep(value, for: key, stamps: before) }
        return value
    }

    package func keep(_ value: Value, for key: Key, stamps: [SnapshotTailOpLog.FileStamp?]) {
        guard stamps.allSatisfy({ $0 != nil && $0 != .absent }) else { return }
        cache.withLock { state in
            if state.entries.updateValue((stamps, value), forKey: key) != nil {
                state.oldestFirst.removeAll { $0 == key }
            }
            state.oldestFirst.append(key)
            if state.entries.count > capacity {
                let oldest = state.oldestFirst.removeFirst()
                state.entries.removeValue(forKey: oldest)
            }
        }
    }
}
