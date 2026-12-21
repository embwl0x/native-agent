import Foundation
import CryptoKit
import Dispatch
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `SessionHistoryReader.swift` | Match exact live row bytes for replay, search evidence and admitted prefixes, preserving provenance and damage evidence |

public struct SessionHistoryReadStats: Sendable, Equatable {
    public let mode: String
    public let sourceBytes: Int64
    public let bytesRead: Int64
    public let linesRead: Int
    public let decodedCount: Int
    public let malformedRowCount: Int
    public let invalidShapeRowCount: Int
    public let damageEvidence: [String]
    public let returnedCount: Int
    public let excludedByRunId: Int
    public let truncated: Bool
    public let decodeCacheHits: Int
    public let decodeCacheMisses: Int
    public let memoKeyWrites: Int
    public let splitNanoseconds: UInt64
    public let rowMemoNanoseconds: UInt64
    public let selectNanoseconds: UInt64
    public let memoWriteNanoseconds: UInt64

    public init(
        mode: String,
        sourceBytes: Int64 = 0,
        bytesRead: Int64 = 0,
        linesRead: Int = 0,
        decodedCount: Int = 0,
        malformedRowCount: Int = 0,
        invalidShapeRowCount: Int = 0,
        damageEvidence: [String] = [],
        excludedByRunId: Int = 0,
        returnedCount: Int = 0,
        truncated: Bool = false,
        decodeCacheHits: Int = 0,
        decodeCacheMisses: Int = 0,
        memoKeyWrites: Int = 0,
        splitNanoseconds: UInt64 = 0,
        rowMemoNanoseconds: UInt64 = 0,
        selectNanoseconds: UInt64 = 0,
        memoWriteNanoseconds: UInt64 = 0
    ) {
        self.mode = mode
        self.sourceBytes = sourceBytes
        self.bytesRead = bytesRead
        self.linesRead = linesRead
        self.decodedCount = decodedCount
        self.malformedRowCount = malformedRowCount
        self.invalidShapeRowCount = invalidShapeRowCount
        self.damageEvidence = damageEvidence
        self.excludedByRunId = excludedByRunId
        self.returnedCount = returnedCount
        self.truncated = truncated
        self.decodeCacheHits = decodeCacheHits
        self.decodeCacheMisses = decodeCacheMisses
        self.memoKeyWrites = memoKeyWrites
        self.splitNanoseconds = splitNanoseconds
        self.rowMemoNanoseconds = rowMemoNanoseconds
        self.selectNanoseconds = selectNanoseconds
        self.memoWriteNanoseconds = memoWriteNanoseconds
    }
}

public struct SessionHistoryReadResult: Sendable {
    public fileprivate(set) var messages: [HistoryChatMessage]
    public fileprivate(set) var stats: SessionHistoryReadStats

    public init(messages: [HistoryChatMessage], stats: SessionHistoryReadStats) {
        self.messages = messages
        self.stats = stats
    }

    public func checkedMessages() throws -> [HistoryChatMessage] {
        guard !["invalid_session_id", "read_failed", "invalid_encoding", "damaged_history"].contains(stats.mode),
              stats.malformedRowCount == 0, stats.invalidShapeRowCount == 0 else {
            throw SessionTranscriptError(
                errorDescription: """
                    Conversation history is unavailable (\(stats.mode), \(stats.malformedRowCount) malformed rows, \(stats.invalidShapeRowCount) invalid \
                    message rows). \(stats.damageEvidence.joined(separator: "; ")). Repair the retained transcript before reading it.
                    """)
        }
        return messages
    }
}

private struct SessionHistoryLineReadResult: Sendable {
    let lines: [String]
    let sourceBytes: Int64
    let bytesRead: Int64
    let truncated: Bool
    var invalidEncoding = false
}


public actor SessionHistoryReader {
    private struct PromptRowMemo: Sendable {
        typealias Rows = [Data: (row: DecodedRow, read: UInt64)]
        var rows = Rows()
        var bytes = 0
        var reads: UInt64 = 0

        mutating func store(_ row: DecodedRow, for key: Data) {
            if rows.updateValue((row, reads), forKey: key) == nil { bytes += key.count }
        }
    }
    private static let promptRowMemo = Mutex(PromptRowMemo())
    private static let promptRowMemoMaximumBytes = 48 * 1024 * 1024
    private static let relevanceFullReadMaximumBytes = 128 * 1024
    private static let relevanceSampleMaximumBytes = 96 * 1024
    private static let relevanceSampleWindowCount = 8

    package nonisolated let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func messagesWithStats(
        forSessionId id: String,
        limit: Int? = nil,
        strictEvidence: Bool = false,
        maximumBytes: Int? = nil,
        transcriptURL: URL? = nil
    ) async throws -> SessionHistoryReadResult {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            return SessionHistoryReadResult(
                messages: [],
                stats: SessionHistoryReadStats(mode: "invalid_session_id")
            )
        }
        let path = try transcriptPath(for: safeId, transcriptURL: transcriptURL)
        if let limit, limit == 0 {
            return SessionHistoryReadResult(
                messages: [],
                stats: SessionHistoryReadStats(mode: "limit_zero")
            )
        }
        let lines: [String]
        let sourceBytes: Int64
        let bytesRead: Int64
        let truncatedRead: Bool
        let mode: String
        if let limit, limit > 0, !strictEvidence {
            let handle: FileHandle
            do { handle = try FileHandle(forReadingFrom: path) }
            catch let error as CocoaError where error.isFileAbsent {
                return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "missing"))
            }
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var readFailure: (any Error)?
            let selectionLines = limit > Int.max / 3 ? Int.max : limit * 3
            let result = Self.tailLinesResult(
                size: Int(size),
                minimumLineCount: max(64, selectionLines),
                maximumBytes: maximumBytes
            ) { offset, count in
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    let chunk = try handle.read(upToCount: count)
                    guard chunk?.count == count else { throw CocoaError(.fileReadCorruptFile) }
                    return chunk
                } catch { readFailure = error; return nil }
            }
            if let readFailure { throw readFailure }
            lines = result.lines
            sourceBytes = result.sourceBytes
            bytesRead = result.bytesRead
            truncatedRead = result.truncated
            mode = result.invalidEncoding ? "invalid_encoding" : "tail"
        } else {
            let data: Data
            do {
                data = try Data(contentsOf: path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return SessionHistoryReadResult(
                    messages: [],
                    stats: SessionHistoryReadStats(mode: "missing")
                )
            }
            if strictEvidence, limit == nil, transcriptURL == nil || path.path == Self.liveTranscript(safeId, in: dataRoot).path {
                return Self.decodeTranscriptRows(data, forReplay: false)
            }
            let text: String
            do {
                guard let decoded = String(data: data, encoding: .utf8) else {
                    return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(
                        mode: "invalid_encoding", sourceBytes: Int64(data.count), bytesRead: Int64(data.count)
                    ))
                }
                text = decoded
            }
            lines = Self.transcriptLines(text)
            sourceBytes = Int64(data.count)
            bytesRead = Int64(data.count)
            truncatedRead = false
            mode = "full"
        }
        let decodeResult = Self.decodeMessages(from: lines)
        var msgs = decodeResult.messages
        let damaged = decodeResult.malformedRowCount > 0 || decodeResult.invalidShapeRowCount > 0
        if damaged { msgs = [] }
        let decodedCount = msgs.count
        var truncated = truncatedRead
        if let limit, limit >= 0, msgs.count > limit {
            msgs = Array(msgs.suffix(limit))
            truncated = true
        }
        return SessionHistoryReadResult(
            messages: msgs,
            stats: SessionHistoryReadStats(
                mode: damaged ? "damaged_history" : mode,
                sourceBytes: sourceBytes,
                bytesRead: bytesRead,
                linesRead: lines.count,
                decodedCount: decodedCount,
                malformedRowCount: decodeResult.malformedRowCount,
                invalidShapeRowCount: decodeResult.invalidShapeRowCount,
                damageEvidence: decodeResult.damageEvidence,
                returnedCount: msgs.count,
                truncated: truncated
            )
        )
    }

    package nonisolated static func continuityMessages(
        forSessionId id: String,
        dataRoot: URL,
        matching: @Sendable (HistoryChatMessage) -> Bool
    ) throws -> [HistoryChatMessage]? {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else { throw CocoaError(.fileReadInvalidFileName) }
        let path = Self.liveTranscript(safeId, in: dataRoot)
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let maximumRowBytes = 1024 * 1024
        var remaining = size
        var pending = Data()
        var tail: [(message: HistoryChatMessage, bytes: Int)] = []
        var tailBytes = 0

        func admit(_ line: Data) throws -> Bool {
            guard line.count <= maximumRowBytes else { return false }
            guard let text = String(data: line, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            let decoded = Self.decodeMessages(from: [text])
            guard decoded.malformedRowCount == 0, decoded.invalidShapeRowCount == 0 else {
                throw CocoaError(.coderReadCorrupt)
            }
            for message in decoded.messages {
                guard matching(message) else { return false }
                tail.append((message, line.count))
                tailBytes += line.count
                while tail.count > 1 || tailBytes > 64 * 1024 {
                    tailBytes -= tail.removeFirst().bytes
                }
            }
            return true
        }

        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: Int(min(remaining, 64 * 1024))),
                  !chunk.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            remaining -= UInt64(chunk.count)
            pending.append(chunk)
            while let newline = pending.firstIndex(of: ContactThread.transcriptLineFeed) {
                guard try admit(ContactThread.transcriptRowBytes(pending[..<newline], terminated: true)) else { return nil }
                pending.removeSubrange(...newline)
            }
            guard pending.count <= maximumRowBytes else { return nil }
        }
        if !pending.isEmpty, try !admit(pending) { return nil }
        let settled = try FileManager.default.attributesOfItem(atPath: path.path)
        for key in [FileAttributeKey.size, .modificationDate, .systemFileNumber] {
            guard let before = attributes[key] as? NSObject,
                  let after = settled[key] as? NSObject, before == after else {
                throw CocoaError(.fileReadUnknown)
            }
        }
        return tail.map(\.message)
    }

    public func transcriptBytes(forSessionId id: String) throws -> (bytes: Data?, fileNanoseconds: UInt64) {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            throw SessionTranscriptError(
                errorDescription: "Conversation history has an invalid session id. Select a valid conversation before continuing.")
        }
        let path = Self.liveTranscript(safeId, in: dataRoot)
        let start = DispatchTime.now().uptimeNanoseconds
        do { return try (Data(contentsOf: path), DispatchTime.now().uptimeNanoseconds &- start) }
        catch CocoaError.fileReadNoSuchFile { return (nil, DispatchTime.now().uptimeNanoseconds &- start) }
    }

    public nonisolated func promptMessagesWithStats(
        transcript: Data?
    ) -> SessionHistoryReadResult {
        guard let transcript else {
            return SessionHistoryReadResult(
                messages: [],
                stats: SessionHistoryReadStats(mode: "missing")
            )
        }
        return Self.decodeTranscriptRows(transcript, forReplay: true)
    }

    nonisolated static func decodeTranscriptRows(
        _ transcript: Data, forReplay: Bool, stopAfter: ((_ id: String, _ awaiting: Bool) -> Bool)? = nil
    ) -> SessionHistoryReadResult {
        func invalidEncoding() -> SessionHistoryReadResult {
            SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(
                mode: "invalid_encoding", sourceBytes: Int64(transcript.count), bytesRead: Int64(transcript.count)))
        }
        let splitStart = DispatchTime.now().uptimeNanoseconds
        var lines: [Data] = []
        let tail = ContactThread.visitCompleteRows(in: transcript) { lines.append($0) }
        if tail < transcript.endIndex { lines.append(transcript[tail...]) }
        let selectStart = DispatchTime.now().uptimeNanoseconds
        var decoded = DecodedMessages()
        decoded.messages.reserveCapacity(lines.count)
        var snapshot = Self.promptRowMemo.withLock { $0 }
        var hits = Set<PromptRowMemo.Rows.Index>()
        hits.reserveCapacity(min(lines.count, snapshot.rows.count))
        var misses: [Data: DecodedRow] = [:]
        if lines.count > snapshot.rows.count { misses.reserveCapacity(lines.count - snapshot.rows.count) }
        var rowMemoNs: UInt64 = 0
        var mode = forReplay ? "replay_full" : "full"
        var linesRead = lines.count
        for (position, line) in lines.enumerated() {
            let start = DispatchTime.now().uptimeNanoseconds
            let row: DecodedRow
            if let index = snapshot.rows.index(forKey: line) {
                hits.insert(index)
                row = snapshot.rows.values[index].row
            } else if let repeated = misses[line] {
                row = repeated
            } else {
                if line.first == 0x7b, line.last == 0x7d {
                    do { _ = try UTF8Span(validating: line.span) }
                    catch { return invalidEncoding() }
                    row = decodeObject(line)
                } else {
                    guard let text = String(data: line, encoding: .utf8) else { return invalidEncoding() }
                    guard let fresh = decodeNonblankRow(text) else { continue }
                    row = fresh
                }
                misses[transcript.subdata(in: line.startIndex..<line.endIndex)] = row
            }
            rowMemoNs &+= DispatchTime.now().uptimeNanoseconds &- start
            let awaiting = forReplay && row.awaitingConsumption
            if !awaiting { decoded.admit(row, number: position + 1, bytes: line) }
            if let stopAfter, let id = row.value?.objectValue?["id"]?.stringValue, stopAfter(id, awaiting) {
                let suffix = transcript[line.endIndex...]
                do { _ = try UTF8Span(validating: suffix.span) }
                catch { return invalidEncoding() }
                mode = "admitted_prefix"
                linesRead = position + 1
                break
            }
        }
        let result = decoded.selected(mode: mode, sourceBytes: Int64(transcript.count),
            bytesRead: Int64(transcript.count), linesRead: linesRead, truncated: linesRead < lines.count, unique: forReplay)
        let selectNs = (DispatchTime.now().uptimeNanoseconds &- selectStart) &- rowMemoNs
        let memoWriteStart = DispatchTime.now().uptimeNanoseconds
        var keyWrites = misses.count
        Self.promptRowMemo.withLock { memo in
            let unchanged = memo.reads == snapshot.reads
            memo.reads += 1
            if unchanged {
                snapshot.rows = [:]
                for index in hits { memo.rows.values[index].read = memo.reads }
            } else {
                for index in hits {
                    let (key, kept) = snapshot.rows[index]
                    memo.store(kept.row, for: key)
                }
                keyWrites += hits.count
            }
            for (key, row) in misses { memo.store(row, for: key) }
            guard memo.bytes > Self.promptRowMemoMaximumBytes else { return }
            let oldest = memo.rows.map { (key: $0.key, read: $0.value.read) }.sorted { $0.read < $1.read }
            for entry in oldest {
                guard memo.bytes > Self.promptRowMemoMaximumBytes else { break }
                memo.rows[entry.key] = nil
                memo.bytes -= entry.key.count
            }
        }
        let memoWriteNs = DispatchTime.now().uptimeNanoseconds &- memoWriteStart
        let stats = result.stats
        return SessionHistoryReadResult(messages: result.messages, stats: SessionHistoryReadStats(
            mode: stats.mode, sourceBytes: stats.sourceBytes, bytesRead: stats.bytesRead,
            linesRead: stats.linesRead, decodedCount: stats.decodedCount,
            malformedRowCount: stats.malformedRowCount, invalidShapeRowCount: stats.invalidShapeRowCount,
            damageEvidence: stats.damageEvidence,
            excludedByRunId: stats.excludedByRunId, returnedCount: stats.returnedCount,
            truncated: stats.truncated, decodeCacheHits: hits.count, decodeCacheMisses: misses.count,
            memoKeyWrites: keyWrites,
            splitNanoseconds: selectStart &- splitStart, rowMemoNanoseconds: rowMemoNs,
            selectNanoseconds: selectNs, memoWriteNanoseconds: memoWriteNs))
    }

    package nonisolated func admittedPrefix(transcript: Data?) throws -> (boundary: String, withheld: [String])? {
        guard let transcript else { return nil }
        var order: [(id: String, awaiting: Bool)] = []
        let read = Self.decodeTranscriptRows(transcript, forReplay: true) { id, awaiting in
            order.append((id, awaiting))
            return false
        }
        guard let boundary = try read.checkedMessages().last?.savedMessageID else { return nil }
        let withheld = order.prefix { $0.id != boundary }.compactMap { $0.awaiting ? $0.id : nil }
        return (boundary, withheld)
    }

    package nonisolated func promptMessages(transcript: Data?, through boundary: String, withholding withheld: [String]) throws -> [HistoryChatMessage] {
        let unreadable = SessionTranscriptError(errorDescription: "Its transcript is missing or is not UTF-8 text.")
        guard let transcript else { throw unreadable }
        var found = false
        let prefix = Self.decodeTranscriptRows(transcript, forReplay: true) { id, _ in
            found = id == boundary
            return found
        }
        guard prefix.stats.mode != "invalid_encoding" else { throw unreadable }
        guard found else {
            throw SessionTranscriptError(errorDescription: "It no longer holds the message \(boundary) the line was born at.")
        }
        let messages = try prefix.checkedMessages()
        guard !withheld.isEmpty else { return messages }
        let hidden = Set(withheld)
        return messages.filter { $0.savedMessageID.map { !hidden.contains($0) } ?? true }
    }

    public func relevanceMessagesWithStats(
        forSessionId id: String,
        transcriptURL: URL? = nil
    ) throws -> SessionHistoryReadResult {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "invalid_session_id"))
        }
        let path = try transcriptPath(for: safeId, transcriptURL: transcriptURL)
        guard FileManager.default.fileExists(atPath: path.path) else {
            return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "missing"))
        }
        guard let handle = try? FileHandle(forReadingFrom: path), let size = try? handle.seekToEnd() else {
            return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "read_failed"))
        }
        var unread = false
        let result = relevanceMessagesWithStats(size: Int(size)) { offset, count in
            let chunk = (try? handle.seek(toOffset: UInt64(offset))).flatMap { _ in try? handle.read(upToCount: count) }
            if chunk?.count != count { unread = true }
            return chunk
        }
        return unread ? SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "read_failed")) : result
    }

    private nonisolated static func liveTranscript(_ safeId: String, in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat/messages/\(safeId).jsonl")
    }

    package nonisolated func transcriptPath(for safeId: String, transcriptURL: URL?) throws -> URL {
        let path = transcriptURL ?? Self.liveTranscript(safeId, in: dataRoot)
        let parent = path.resolvingSymlinksInPath().deletingLastPathComponent()
        guard ["chat/messages", "chat/archive/messages"].contains(where: {
            parent.path == dataRoot.appendingPathComponent($0).resolvingSymlinksInPath().path
        }) else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "That conversation's file is outside the folders conversations live in. Its data was left unchanged."])
        }
        return path
    }

    package func checkedSavedMessages(forSessionId id: String) throws -> [HistoryChatMessage] {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = try transcriptPath(for: safeId, transcriptURL: nil)
        let data = try Data(contentsOf: path)
        let (messages, report) = DurableFiles.decodeJSONL(data) { (value, _) -> HistoryChatMessage? in
            DecodedRow(value).message
        }
        guard report.isClean else { throw CocoaError(.fileReadCorruptFile) }
        return messages
    }

    func checkedSavedRows(forSessionId id: String) throws -> [JSONValue] {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = try transcriptPath(for: safeId, transcriptURL: nil)
        guard let saved = DurableFiles.cachedJSONL(path, at: ContactThread.regularFileRevision(at: path)) else {
            return try checkedSavedMessages(forSessionId: safeId).map { $0.extras ?? .null }
        }
        guard saved.report.isClean, saved.rows.count == saved.report.physicalLineCount else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for value in saved.rows {
            guard case .object(let row) = value, ContactThread.Line.isSavedMessage(row) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return saved.rows
    }

    package nonisolated static func appendCompleteMessages(
        from data: Data, sourceBytes: Int64, to history: inout SessionHistoryReadResult
    ) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            history = SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(
                mode: "invalid_encoding", sourceBytes: sourceBytes, bytesRead: sourceBytes))
            return
        }
        let lines = transcriptLines(text)
        let previous = history.stats
        let decoded = decodeMessages(from: lines, startingLine: previous.linesRead)
        let malformed = try adding(previous.malformedRowCount, decoded.malformedRowCount)
        let invalidShape = try adding(previous.invalidShapeRowCount, decoded.invalidShapeRowCount)
        let damaged = malformed > 0 || invalidShape > 0
        if damaged { history.messages.removeAll() }
        else { history.messages.append(contentsOf: decoded.messages) }
        history.stats = SessionHistoryReadStats(
            mode: damaged ? "damaged_history" : "full",
            sourceBytes: sourceBytes, bytesRead: sourceBytes,
            linesRead: try adding(previous.linesRead, lines.count),
            decodedCount: history.messages.count,
            malformedRowCount: malformed, invalidShapeRowCount: invalidShape,
            damageEvidence: Array((previous.damageEvidence + decoded.damageEvidence).prefix(8)),
            excludedByRunId: previous.excludedByRunId,
            returnedCount: history.messages.count, truncated: false)
    }

    private nonisolated static func adding(_ left: Int, _ right: Int) throws -> Int {
        let sum = left.addingReportingOverflow(right)
        guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
        return sum.partialValue
    }

    private nonisolated func relevanceMessagesWithStats(
        size: Int,
        bytes: (_ offset: Int, _ count: Int) -> Data?
    ) -> SessionHistoryReadResult {
        let lineRead: SessionHistoryLineReadResult
        let mode: String
        if size <= Self.relevanceFullReadMaximumBytes {
            guard let whole = bytes(0, size) else {
                return SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "read_failed"))
            }
            lineRead = Self.allLinesResult(from: whole)
            mode = "relevance_full_small"
        } else {
            lineRead = Self.sampledLinesResult(
                size: size,
                maximumBytes: Self.relevanceSampleMaximumBytes,
                windowCount: Self.relevanceSampleWindowCount,
                bytes: bytes
            )
            mode = "relevance_sampled"
        }
        return Self.selectionResult(lineRead, mode: mode)
    }

    private nonisolated static func selectionResult(
        _ lineRead: SessionHistoryLineReadResult, mode: String
    ) -> SessionHistoryReadResult {
        let rows = decodeMessages(from: lineRead.lines, excludingAwaitingConsumption: true)
        return rows.selected(mode: mode, sourceBytes: lineRead.sourceBytes, bytesRead: lineRead.bytesRead,
                             linesRead: lineRead.lines.count, truncated: lineRead.truncated, invalidEncoding: lineRead.invalidEncoding)
    }

    private nonisolated static func tailLinesResult(
        size: Int,
        minimumLineCount: Int,
        maximumBytes: Int? = nil,
        bytes: (_ offset: Int, _ count: Int) -> Data?
    ) -> SessionHistoryLineReadResult {
        guard minimumLineCount > 0, size > 0 else {
            return SessionHistoryLineReadResult(lines: [], sourceBytes: 0, bytesRead: 0, truncated: false)
        }
        let byteLimit = max(1, maximumBytes ?? Int.max)
        var offset = size
        var chunks: [Data] = []
        var lineCount = 0
        while offset > 0 && lineCount <= minimumLineCount && size - offset < byteLimit {
            let readSize = min(64 * 1024, offset, byteLimit - (size - offset))
            offset -= readSize
            guard let chunk = bytes(offset, readSize), chunk.count == readSize else {
                return SessionHistoryLineReadResult(
                    lines: [], sourceBytes: Int64(size), bytesRead: Int64(size - offset), truncated: offset > 0)
            }
            lineCount += chunk.reduce(0) { count, byte in count + (byte == ContactThread.transcriptLineFeed ? 1 : 0) }
            chunks.append(chunk)
        }
        var complete = chunks.reversed().reduce(into: Data(capacity: size - offset)) { $0.append($1) }
        if offset > 0, let newline = complete.firstIndex(of: ContactThread.transcriptLineFeed) { complete.removeSubrange(...newline) }
        guard let text = String(data: complete, encoding: .utf8) else {
            return SessionHistoryLineReadResult(lines: [], sourceBytes: Int64(size), bytesRead: Int64(size - offset), truncated: offset > 0,
                invalidEncoding: true)
        }
        var lines = transcriptLines(text)
        if lines.count > minimumLineCount {
            lines = Array(lines.suffix(minimumLineCount))
        }
        return SessionHistoryLineReadResult(
            lines: lines,
            sourceBytes: Int64(size),
            bytesRead: Int64(size - offset),
            truncated: offset > 0
        )
    }

    private nonisolated static func transcriptLines(_ text: String) -> [String] {
        ContactThread.splitTranscriptLines(text) { String(decoding: $0, as: UTF8.self) }
    }

    private nonisolated static func allLinesResult(from data: Data) -> SessionHistoryLineReadResult {
        guard let text = String(data: data, encoding: .utf8) else {
            return SessionHistoryLineReadResult(lines: [], sourceBytes: Int64(data.count), bytesRead: Int64(data.count), truncated: false,
                invalidEncoding: true)
        }
        let lines = transcriptLines(text)
        return SessionHistoryLineReadResult(
            lines: lines,
            sourceBytes: Int64(data.count),
            bytesRead: Int64(data.count),
            truncated: false
        )
    }

    private nonisolated static func sampledLinesResult(
        size: Int,
        maximumBytes: Int,
        windowCount: Int,
        bytes: (_ offset: Int, _ count: Int) -> Data?
    ) -> SessionHistoryLineReadResult {
        guard maximumBytes > 0, windowCount > 0, size > 0 else {
            return SessionHistoryLineReadResult(lines: [], sourceBytes: 0, bytesRead: 0, truncated: false)
        }
        let effectiveCount = min(windowCount, maximumBytes)
        let windowSize = max(1, maximumBytes / effectiveCount)
        let readableWindow = min(windowSize, size)
        let maximumStart = size - readableWindow
        var lines: [String] = []
        var bytesRead: Int64 = 0

        for index in 1...effectiveCount {
            let fraction = Double(index) / Double(effectiveCount + 1)
            let start = Int(Double(maximumStart) * fraction)
            guard let window = bytes(start, readableWindow) else { continue }
            bytesRead += Int64(window.count)
            var lower = window.startIndex
            var upper = window.endIndex
            if start > 0 {
                guard let newline = window.firstIndex(of: ContactThread.transcriptLineFeed) else { continue }
                lower = window.index(after: newline)
            }
            if start + window.count < size {
                guard let newline = window.lastIndex(of: ContactThread.transcriptLineFeed), newline >= lower else { continue }
                upper = window.index(after: newline)
            }
            guard lower < upper else { continue }
            guard let text = String(data: window[lower..<upper], encoding: .utf8) else {
                return SessionHistoryLineReadResult(lines: [], sourceBytes: Int64(size), bytesRead: bytesRead, truncated: true, invalidEncoding: true)
            }
            lines.append(contentsOf: transcriptLines(text))
        }
        return SessionHistoryLineReadResult(
            lines: lines,
            sourceBytes: Int64(size),
            bytesRead: bytesRead,
            truncated: bytesRead < Int64(size)
        )
    }
    package struct DecodedRow: Sendable {
        package let value: JSONValue?
        package let role: String?
        package let content: String?
        package let timestamp: String?
        package let message: HistoryChatMessage?

        fileprivate var awaitingConsumption: Bool {
            value?.objectValue?["metadata"]?.objectValue?["awaitingConsumption"] == .bool(true)
        }

        init(_ value: JSONValue?) {
            self.value = value
            guard let row = value?.objectValue, let line = SessionHistoryReader.checkedLine(row) else {
                role = nil; content = nil; timestamp = nil; message = nil
                return
            }
            role = row["role"]?.stringValue
            content = row["content"]?.stringValue
            timestamp = line.timestamp
            if let role, let content {
                message = HistoryChatMessage(role: role, content: content, timestamp: timestamp ?? "", extras: value,
                    date: line.date, needsContactName: role == "user" && line.source != nil)
            } else { message = nil }
        }
    }

    package nonisolated static func decodeRow(_ line: String) -> DecodedRow {
        decodeNonblankRow(line) ?? DecodedRow(nil)
    }

    private nonisolated static func decodeNonblankRow(_ line: String) -> DecodedRow? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return decodeObject(Data(trimmed.utf8))
    }

    private nonisolated static func decodeObject(_ lineData: Data) -> DecodedRow {
        let parsed: JSONValue? = autoreleasepool {
            (try? ContactThread.decodeRow(lineData)).map(JSONValue.object)
        }
        return DecodedRow(parsed)
    }

    private nonisolated static func checkedLine(_ row: [String: JSONValue]) -> ContactThread.Line? {
        guard row["id"]?.stringValue?.isEmpty == false else { return nil }
        let line = ContactThread.Line(row)
        return line.provenanceFailure == nil ? line : nil
    }

    private nonisolated static func decodeMessages(
        from lines: [String], excludingAwaitingConsumption: Bool = false, startingLine: Int = 0
    ) -> DecodedMessages {
        var decoded = DecodedMessages()
        decoded.messages.reserveCapacity(lines.count)
        for (position, line) in lines.enumerated() {
            guard let row = decodeNonblankRow(line), !excludingAwaitingConsumption || !row.awaitingConsumption else { continue }
            decoded.admit(row, number: startingLine + position + 1, bytes: Data(line.utf8))
        }
        return decoded
    }

    private static func uniqueMessages(_ messages: some Sequence<HistoryChatMessage>) -> [HistoryChatMessage] {
        var seen: Set<String> = []
        var out: [HistoryChatMessage] = []
        out.reserveCapacity(messages.underestimatedCount)
        for message in messages {
            guard let key = message.historyIdentity(), seen.insert(key).inserted else { continue }
            out.append(message)
        }
        return out
    }

    private struct DecodedMessages {
        var messages: [HistoryChatMessage] = []
        var malformedRowCount = 0
        var invalidShapeRowCount = 0
        var damageEvidence: [String] = []

        mutating func admit(_ row: DecodedRow, number: Int, bytes: @autoclosure () -> Data) {
            if let message = row.message {
                messages.append(message)
                return
            }
            if row.value == nil { malformedRowCount += 1 }
            else { invalidShapeRowCount += 1 }
            guard damageEvidence.count < 8 else { return }
            damageEvidence.append("selected row \(number) sha256 "
                + SHA256.hash(data: bytes()).map { String(format: "%02x", $0) }.joined())
        }

        func selected(mode: String, sourceBytes: Int64, bytesRead: Int64, linesRead: Int, truncated: Bool,
                      invalidEncoding: Bool = false, unique: Bool = true) -> SessionHistoryReadResult {
            let damaged = malformedRowCount > 0 || invalidShapeRowCount > 0
            let decoded = damaged || invalidEncoding ? [] : messages
            let out = unique ? SessionHistoryReader.uniqueMessages(decoded) : decoded
            return SessionHistoryReadResult(
                messages: out,
                stats: SessionHistoryReadStats(
                    mode: invalidEncoding ? "invalid_encoding" : damaged ? "damaged_history" : mode,
                    sourceBytes: sourceBytes,
                    bytesRead: bytesRead,
                    linesRead: linesRead,
                    decodedCount: decoded.count,
                    malformedRowCount: malformedRowCount,
                    invalidShapeRowCount: invalidShapeRowCount,
                    damageEvidence: damageEvidence,
                    returnedCount: out.count,
                    truncated: truncated || decoded.count != out.count
                )
            )
        }
    }

}
