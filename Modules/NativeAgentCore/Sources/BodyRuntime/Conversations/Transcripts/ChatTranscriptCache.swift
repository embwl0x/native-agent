import Foundation
import Darwin
@_exported import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import SenseCore
import ProviderRouting
import CloudKit
import MindCore
import Observation
import MacNerves
import DeskCore
import Synchronization
import os
import OSLog
import Combine
import UserNotifications
import ImageIO
import UniformTypeIdentifiers
import AppKit
import CoreGraphics
// Blueprint: | `ChatTranscriptCache.swift` | Revision-checked saved rows and backward JSONL paging for transcript readers |

struct TranscriptExtent: Sendable {
    var rows: Int
    var anchors: [String: Int] = [:]

    mutating func locate(in messages: [HistoryChatMessage], newer: Int = 0) {
        guard !anchors.isEmpty else { return }
        for index in messages.indices.reversed() {
            guard let id = messages[index].extras?.objectValue?["id"]?.stringValue,
                  let preceding = anchors.removeValue(forKey: id) else { continue }
            let distance = newer + (messages.count - index)
            rows = max(rows, distance + min(preceding, Int.max - distance))
            if anchors.isEmpty { return }
        }
    }

    func covered(by count: Int) -> Bool { count >= rows && anchors.isEmpty }
}

public actor ChatTranscriptCache {
    static let shared = ChatTranscriptCache()

    private struct Entry {
        let identity: SnapshotTailOpLog.FileStamp
        var history: SessionHistoryReadResult
        let offset: Int64?
        let boundary: Data
        var earlierEnd = 0
    }

    private var entries: [String: Entry] = [:]
    private var recentPaths: [String] = []
    private let maximumSessions = 8

    @concurrent nonisolated func shellProjections(
        for sessions: [NativeAgentShared.ChatSession], dataRoot: URL,
        cached: [String: ChatShellOpeningLine.OpeningLine]
    ) async throws -> [String: ChatShellOpeningLine.OpeningLine] {
        var projections: [String: ChatShellOpeningLine.OpeningLine] = [:]
        for session in sessions {
            try Task.checkCancellation()
            let revision = ChatShellOpeningLine.revision(for: session)
            if let hit = cached[session.id], hit.revision == revision, hit.issue == nil {
                projections[session.id] = hit
            } else {
                do {
                    var projection = try ChatShellOpeningLine.read(
                        sessionID: session.id, expectsMessages: (session.messageCount ?? 0) > 0, dataRoot: dataRoot)
                    if session.messageCount == 0 { projection.issue = nil }
                    projection.revision = revision
                    projection.lastTurn = try ChatShellOpeningLine.readLastTurn(sessionID: session.id, dataRoot: dataRoot)
                    projections[session.id] = projection
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    projections[session.id] = .init(revision: revision,
                        issue: UserFacingError.cause(error, action: "read this conversation's transcript"))
                }
            }
        }
        return projections
    }

    func history(at path: URL, cached: Bool = true, extent: TranscriptExtent? = nil) async throws
        -> (history: SessionHistoryReadResult, cacheHit: Bool) {
        let key = path.path
        let before = ContactThread.regularFileRevision(at: path)
        var entry = entries.removeValue(forKey: key)
        recentPaths.removeAll { $0 == key }
        if cached, let before, let hit = entry, hit.identity == before {
            var demand = extent
            demand?.locate(in: hit.history.messages)
            if !hit.history.stats.truncated || demand?.covered(by: hit.history.messages.count) == true {
                store(hit, for: key)
                return (hit.history, true)
            }
        }
        let root = path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let extent {
            let reader = SessionHistoryReader(dataRoot: root)
            guard let id = NativeAgentChatSessionID.normalizedPathComponent(path.deletingPathExtension().lastPathComponent) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let source = try reader.transcriptPath(for: id, transcriptURL: nil)
            let held = cached && entry?.identity == before ? entry : nil
            let page: Entry
            do { page = try Self.extend(held, at: source, through: extent) }
            catch let error as CocoaError where error.isFileAbsent {
                return (SessionHistoryReadResult(messages: [], stats: .init(mode: "missing")), false)
            }
            if ContactThread.regularFileRevision(at: source) == page.identity { store(page, for: key) }
            return (page.history, false)
        }
        if cached, let offset = entry?.offset,
           case .present(_, _, let size, _, _, _, _)? = before, size > offset {
            let reader = SessionHistoryReader(dataRoot: root)
            let id = path.deletingPathExtension().lastPathComponent
            if let safeID = NativeAgentChatSessionID.normalizedPathComponent(id) {
                let source = try reader.transcriptPath(for: safeID, transcriptURL: nil)
                if let appended = try appendHistory(at: source, key: key, id: safeID, entry: &entry) { return appended }
            }
        }
        let history = try await SessionHistoryReader(dataRoot: root).messagesWithStats(
            forSessionId: path.deletingPathExtension().lastPathComponent, strictEvidence: true)
        if !history.stats.truncated, let before, ContactThread.regularFileRevision(at: path) == before, history.stats.mode != "read_failed",
           case .present(_, _, let size, _, _, _, _) = before {
            let boundary: Data?
            do { boundary = try Self.boundary(at: path, identity: before) }
            catch { return (history, false) }
            if let boundary, ContactThread.regularFileRevision(at: path) == before {
                let offset: Int64? = ["full", "damaged_history"].contains(history.stats.mode) ? size : nil
                store(Entry(identity: before, history: history, offset: offset, boundary: boundary), for: key)
            }
        }
        return (history, false)
    }

    private static func extend(_ entry: Entry?, at source: URL, through extent: TranscriptExtent) throws -> Entry {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var info = stat()
        guard unsafe fstat(handle.fileDescriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard let size = Int(exactly: info.st_size), size >= 0 else { throw CocoaError(.fileReadTooLarge) }
        let identity = SnapshotTailOpLog.FileStamp(info)
        let held = entry?.identity == identity ? entry : nil
        let suffix = held?.history.messages ?? []
        var demand = extent
        demand.locate(in: suffix)
        var end = held?.earlierEnd ?? size
        var pages: [[HistoryChatMessage]] = []
        var count = suffix.count
        var bytesRead: Int64 = 0
        while end > 0 && !demand.covered(by: count) {
            try Task.checkCancellation()
            var needed = max(demand.rows - count, demand.anchors.isEmpty ? 1 : 64)
            var chunks: [Data] = []
            var cursor = end
            while cursor > 0 && needed > 0 {
                try Task.checkCancellation()
                let offset = max(0, cursor - 64 * 1024)
                var chunk = try bytes(handle, from: offset, count: cursor - offset)
                bytesRead += Int64(chunk.count)
                cursor = offset
                for index in chunk.indices.reversed() where chunk[index] == ContactThread.transcriptLineFeed {
                    let next = offset + index + 1
                    if next == end { continue }
                    needed -= 1
                    if needed == 0 {
                        cursor = next
                        chunk.removeSubrange(...index)
                        break
                    }
                }
                chunks.append(chunk)
            }
            let data = chunks.reversed().reduce(into: Data(capacity: end - cursor)) { $0.append($1) }
            let rows = try SessionHistoryReader.decodeTranscriptRows(data, forReplay: false).checkedMessages()
            demand.locate(in: rows, newer: count)
            pages.append(rows)
            count += rows.count
            end = cursor
        }
        var messages: [HistoryChatMessage] = []
        messages.reserveCapacity(count)
        for page in pages.reversed() { messages.append(contentsOf: page) }
        messages.append(contentsOf: suffix)
        let stats = SessionHistoryReadStats(mode: end == 0 ? "full" : "tail", sourceBytes: info.st_size,
            bytesRead: bytesRead, linesRead: count - suffix.count, decodedCount: count, returnedCount: count, truncated: end > 0)
        return Entry(identity: identity, history: .init(messages: messages, stats: stats),
                     offset: nil, boundary: Data(), earlierEnd: end)
    }

    private func appendHistory(at source: URL, key: String, id: String, entry: inout Entry?) throws
        -> (history: SessionHistoryReadResult, cacheHit: Bool)? {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: source) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        let result = Result { try readHistory(handle, source: source, key: key, id: id, entry: &entry) }
        do { try handle.close() }
        catch {
            entries[key] = nil
            recentPaths.removeAll { $0 == key }
            if case .failure(let readError) = result {
                throw NSError(domain: "NativeAgent.ChatHistory", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Reading this conversation failed: \(readError.localizedDescription). Closing its file also failed: \(error.localizedDescription)."])
            }
            throw error
        }
        return try result.get()
    }

    private func readHistory(_ handle: FileHandle, source: URL, key: String, id: String, entry: inout Entry?) throws
        -> (history: SessionHistoryReadResult, cacheHit: Bool)? {
        var info = stat()
        guard unsafe fstat(handle.fileDescriptor, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard let size = Int(exactly: info.st_size), size >= 0 else { throw CocoaError(.fileReadTooLarge) }
        let identity = SnapshotTailOpLog.FileStamp(info)
        if let offset = entry?.offset, let heldIdentity = entry?.identity,
           case .present(let device, let inode, _, _, _, _, _) = heldIdentity,
           device == info.st_dev, inode == info.st_ino, offset < info.st_size,
           let start = Int(exactly: offset), let boundary = entry?.boundary,
           boundary.count <= start {
            let checked = try Self.bytes(handle, from: start - boundary.count, count: boundary.count)
            if checked == boundary {
                let appended = try Self.bytes(handle, from: start, count: size - start)
                if appended.last == 0x0A, var held = entry {
                    entry = nil
                    let previousLines = held.history.stats.linesRead
                    try SessionHistoryReader.appendCompleteMessages(from: appended, sourceBytes: Int64(size), to: &held.history)
                    let history = held.history
                    if ["full", "damaged_history"].contains(history.stats.mode) {
                        if appended.dropLast().last != 0x0D, ContactThread.regularFileRevision(at: source) == identity {
                            store(Entry(identity: identity, history: history, offset: Int64(size), boundary: Self.boundary(in: appended)), for: key)
                        }
                        ModuleLog.app("[transcript-tail] session=%@ prefix=%lld appended=%ld rows=%ld", id, offset,
                            appended.count, history.stats.linesRead - previousLines)
                    }
                    return (history, false)
                }
            }
        }
        entry = nil
        return nil
    }

    private static func bytes(_ handle: FileHandle, from offset: Int, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        guard let data = try ContactThread.read(handle, from: UInt64(offset), bytes: count), data.count == count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    private static func boundary(in data: Data) -> Data {
        let preceding = data.dropLast()
        if let newline = preceding.lastIndex(of: 0x0A) { return Data(data[data.index(after: newline)...]) }
        return data
    }

    private static func boundary(at path: URL, identity: SnapshotTailOpLog.FileStamp) throws -> Data? {
        let handle = try FileHandle(forReadingFrom: path)
        let result = Result<Data?, Error> {
            var info = stat()
            guard unsafe fstat(handle.fileDescriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard SnapshotTailOpLog.FileStamp(info) == identity,
                  let size = Int(exactly: info.st_size), size > 0,
                  try bytes(handle, from: size - 1, count: 1).last == 0x0A else { return nil }
            var end = size - 1
            var start = 0
            while end > 0 {
                let offset = max(0, end - 4096)
                let chunk = try bytes(handle, from: offset, count: end - offset)
                if let newline = chunk.lastIndex(of: 0x0A) {
                    start = offset + chunk.distance(from: chunk.startIndex, to: newline) + 1
                    break
                }
                end = offset
            }
            let boundary = try bytes(handle, from: start, count: size - start)
            return boundary.dropLast().last == 0x0D ? nil : boundary
        }
        try handle.close()
        return try result.get()
    }

    private func store(_ entry: Entry, for key: String) {
        entries[key] = entry
        touch(key)
        while recentPaths.count > maximumSessions {
            entries[recentPaths.removeFirst()] = nil
        }
    }

    private func touch(_ key: String) {
        recentPaths.removeAll { $0 == key }
        recentPaths.append(key)
    }
}
