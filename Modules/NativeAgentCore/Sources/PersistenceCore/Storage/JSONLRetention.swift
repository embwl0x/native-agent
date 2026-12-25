import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `JSONLRetention.swift` | Path-owned envelope, capped append and retention cadence. |


final class JSONLCapCheckCounter: Sendable {
    static let shared = JSONLCapCheckCounter()
    private let counts = Mutex<[String: Int]>([:])

    private static let maximumTrackedPaths = 4096

    func recordAppend(path: URL) {
        let key = path.standardizedFileURL.path
        counts.withLock { counts in
            if counts.count >= Self.maximumTrackedPaths, counts[key] == nil {
                counts.removeAll(keepingCapacity: true)
            }
            counts[key, default: 0] += 1
        }
    }

    func isFullCheckDueOnNextAppend(path: URL, stride: Int) -> Bool {
        let key = path.standardizedFileURL.path
        return counts.withLock { ($0[key] ?? 0).isMultiple(of: stride) }
    }
}

private typealias Retention = (retained: Data?, dropped: Int, archive: [Substring]?)

private func selectJSONLRetention(
    at path: URL,
    maxLines: Int? = nil,
    minimumRowsPerKind: Int? = nil,
    trimToLines: Int? = nil,
    maxBytes: Int? = nil,
    trimToBytes: Int? = nil,
    data checkedData: Data? = nil
) throws -> Retention {
    guard (maxLines ?? 0) > 0 || (maxBytes ?? 0) > 0 else { return (nil, 0, []) }
    let size = checkedData?.count ?? ((try? FileManager.default.attributesOfItem(
        atPath: path.path
    ))?[.size] as? NSNumber)?.intValue
    let checkLines = maxLines.map { limit in
        limit > 0 && size.map { $0 >= limit } != false
    } ?? false
    let byteTarget = trimToBytes ?? maxBytes ?? 0
    let checkBytes = maxBytes.map { limit in
        limit > 0 && byteTarget > 0 && byteTarget <= limit && size.map { $0 > limit } != false
    } ?? false
    guard checkLines || checkBytes else { return (nil, 0, []) }
    let data = try checkedData ?? Data(contentsOf: path)
    guard let _ = try? UTF8Span(validating: data.span) else {
        nativeLog("enforceJSONLRetention: %@ is not valid UTF-8 (%d bytes) — cap skipped",
                  path.path, data.count)
        return (nil, 0, nil)
    }
    if !checkBytes, let maxLines {
        let trailingRow = data.isEmpty || data.last == 0x0A ? 0 : 1
        let bytes = data.span
        var count = trailingRow
        for i in 0..<bytes.count where bytes[i] == 0x0A { count += 1 }
        guard count > maxLines else { return (nil, 0, []) }
        if (minimumRowsPerKind ?? 0) <= 0 {
            let dropped = count - min(maxLines, max(1, trimToLines ?? maxLines))
            var start = data.startIndex
            var archive: [Substring] = []
            var remaining = dropped
            for end in data.indices where data[end] == 0x0A {
                if checkedData != nil { archive.append(Substring(String(decoding: data[start..<end], as: UTF8.self))) }
                start = end + 1
                remaining -= 1
                if remaining == 0 { break }
            }
            var retained = data[start...]
            if trailingRow > 0 { retained.append(0x0A) }
            return (retained, dropped, archive)
        }
    }
    let lines = DurableFiles.physicalJSONLLines(data)
    var target = lines.count
    if checkLines, let maxLines, lines.count > maxLines {
        target = min(maxLines, max(1, trimToLines ?? maxLines))
    }
    var reserved = Set<Int>()
    if target < lines.count, let minimumRowsPerKind, minimumRowsPerKind > 0 {
        var retainedPerKind: [String: Int] = [:]
        for index in lines.indices.reversed() {
            guard let row = try? JSONValue.parse(lines[index]),
                  case .object(let object) = row,
                  case .string(let rawKind)? = object["kind"] else { continue }
            let kind = rawKind.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kind.isEmpty, retainedPerKind[kind, default: 0] < minimumRowsPerKind else { continue }
            reserved.insert(index)
            retainedPerKind[kind, default: 0] += 1
            if reserved.count == target { break }
        }
    }
    var extra = target - reserved.count
    var selected: [Int] = []
    var bytes = 0
    for index in lines.indices.reversed() {
        if !reserved.contains(index) {
            guard extra > 0 else { continue }
            extra -= 1
        }
        selected.append(index)
        bytes += lines[index].count + 1
        if selected.count == target { break }
    }
    if checkBytes, let maxBytes, (target == lines.count ? data.count : bytes) > maxBytes {
        var kept = 0
        for index in selected {
            let size = lines[index].count + 1
            if kept > 0, kept + size > byteTarget { break }
            kept += size
        }
        while bytes > kept, let last = selected.popLast() { bytes -= lines[last].count + 1 }
    }
    let dropped = lines.count - selected.count
    guard dropped > 0 else { return (nil, 0, []) }
    var retained = Data(capacity: bytes)
    for index in selected.reversed() {
        retained.append(lines[index])
        retained.append(0x0A)
    }
    guard checkedData != nil else { return (retained, dropped, []) }
    let kept = Set(selected)
    return (retained, dropped, lines.indices.filter { !kept.contains($0) }.map { Substring(String(decoding: lines[$0], as: UTF8.self)) })
}

extension DurableFiles {
    public static func activityEventsPath(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("activity/events.jsonl")
    }

    public static func activityEvent(
        id: String, kind: String, title: String, detail: String, status: String,
        executionId: String?, payload: JSONValue, createdAt: String
    ) -> JSONValue {
        .object([
            "id": .string(id), "kind": .string(kind), "title": .string(title),
            "detail": .string(detail), "status": .string(status),
            "executionId": executionId.map(JSONValue.string) ?? .null,
            "payload": payload, "createdAt": .string(createdAt),
        ])
    }

    public static func appendActivityEvent(
        _ event: JSONValue, to path: URL, logLabel: String
    ) async throws {
        try await appendJSONLCapped(event, to: path, logLabel: logLabel)
    }
}

@concurrent public func appendJSONLCapped(
    _ event: JSONValue,
    to path: URL,
    maxLines: Int = JSONLLineCaps.activityEvents,
    logLabel: String,
    maxBytes: Int? = nil,
    trimToBytes: Int? = nil,
    durable: Bool = false,
    beforePotentialLineCap: (@Sendable ([Substring]?) async throws -> Void)? = nil
) async throws {
    let policy = jsonlPathOwnedCapPolicy(for: path)
    if let policy, policy.maxLines != maxLines {
        nativeLog("%@: %@ has a path-owned cap of %d line(s) — ignoring the call site's %d",
              logLabel, path.lastPathComponent, policy.maxLines, maxLines)
    }
    let effectiveMaxLines = policy?.maxLines ?? maxLines
    let lineCheckStride = policy?.lineCheckStride ?? 1
    let effectiveMaxBytes = policy?.maxBytes ?? maxBytes
    let effectiveTrimToBytes = policy?.trimToBytes ?? trimToBytes ?? effectiveMaxBytes
    let payload = try DurableFiles.serializeJSONL([event])
    try await DurableFiles.withFileLock(path) {
        let shouldCheckLines = lineCheckStride <= 1
            || JSONLCapCheckCounter.shared.isFullCheckDueOnNextAppend(path: path, stride: lineCheckStride)
        func select(_ data: Data?) throws -> Retention {
            try selectJSONLRetention(
                at: path, maxLines: shouldCheckLines ? effectiveMaxLines : nil,
                minimumRowsPerKind: policy?.minimumRowsPerKind, trimToLines: policy?.trimToLines,
                maxBytes: effectiveMaxBytes, trimToBytes: effectiveTrimToBytes, data: data)
        }
        var selection: Retention?
        if let beforePotentialLineCap, shouldCheckLines || effectiveMaxBytes != nil {
            var prospective: Data
            do { prospective = try Data(contentsOf: path) }
            catch CocoaError.fileReadNoSuchFile { prospective = Data() }
            if !prospective.isEmpty, prospective.last != 0x0A { prospective.append(0x0A) }
            prospective.append(payload)
            let planned = try select(prospective)
            try await beforePotentialLineCap(planned.archive)
            selection = planned
        }
        try DurableFiles.appendBytes(payload, to: path, durable: durable, privateFile: true, capped: true)
        if lineCheckStride > 1 { JSONLCapCheckCounter.shared.recordAppend(path: path) }
        let selected = try selection ?? select(nil)
        if let retained = selected.retained {
            try DurableFiles.writeDataAtomicDurable(retained, to: path)
        }
        let dropped = selected.dropped
        if dropped > 0 {
            nativeLog("%@: %@ cap dropped %d line(s)",
                  logLabel, path.lastPathComponent, dropped)
        }
    }
}

public enum JSONLPathOwnedAppendError: Error, Equatable {
    case unregisteredPath(String)
    case rawAppendToPathOwnedFeed(String)
}

public func appendPathOwnedJSONL(
    _ event: JSONValue,
    to path: URL,
    logLabel: String,
    durable: Bool = false,
    beforePotentialLineCap: (@Sendable ([Substring]?) async throws -> Void)? = nil
) async throws {
    guard let policy = jsonlPathOwnedCapPolicy(for: path) else {
        throw JSONLPathOwnedAppendError.unregisteredPath(path.standardizedFileURL.path)
    }
    try await appendJSONLCapped(
        event,
        to: path,
        maxLines: policy.maxLines,
        logLabel: logLabel,
        durable: durable,
        beforePotentialLineCap: beforePotentialLineCap
    )
}
