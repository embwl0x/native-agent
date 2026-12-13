import Synchronization
import Foundation
import Darwin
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
        return counts.withLock { counts in
            if counts.count >= Self.maximumTrackedPaths, counts[key] == nil {
                return true
            }
            return (counts[key] ?? 0).isMultiple(of: stride)
        }
    }
}

private func selectJSONLRetention(
    at path: URL,
    maxLines: Int? = nil,
    minimumRowsPerKind: Int? = nil,
    trimToLines: Int? = nil,
    maxBytes: Int? = nil,
    trimToBytes: Int? = nil,
    data checkedData: Data? = nil
) throws -> (retained: Data?, dropped: [Substring]?) {
    guard (maxLines ?? 0) > 0 || (maxBytes ?? 0) > 0 else { return (nil, []) }
    guard checkedData != nil || FileManager.default.fileExists(atPath: path.path) else { return (nil, []) }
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
    guard checkLines || checkBytes else { return (nil, []) }
    let data = try checkedData ?? Data(contentsOf: path)
    guard String(data: data, encoding: .utf8) != nil else {
        nativeLog("enforceJSONLRetention: %@ is not valid UTF-8 (%d bytes) — cap skipped",
                  path.path, data.count)
        return (nil, nil)
    }
    if !checkBytes, let maxLines {
        let trailingRow = data.isEmpty || data.last == 0x0A ? 0 : 1
        if data.count(where: { $0 == 0x0A }) + trailingRow <= maxLines { return (nil, []) }
    }
    var lines = DurableFiles.physicalJSONLLines(data)
    let original = lines
    let originalCount = lines.count
    var selected = Array(lines.indices)
    if checkLines, let maxLines, lines.count > maxLines {
        let retainedLines = min(maxLines, max(1, trimToLines ?? maxLines))
        var reserved = Set<Int>()
        if let minimumRowsPerKind, minimumRowsPerKind > 0 {
            var retainedPerKind: [String: Int] = [:]
            for index in lines.indices.reversed() {
                guard let row = try? JSONValue.parse(lines[index]),
                      case .object(let object) = row,
                      case .string(let rawKind)? = object["kind"] else { continue }
                let kind = rawKind.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !kind.isEmpty, retainedPerKind[kind, default: 0] < minimumRowsPerKind else { continue }
                reserved.insert(index)
                retainedPerKind[kind, default: 0] += 1
            }
        }
        var kept = Set(lines.indices.suffix(retainedLines))
        kept.formUnion(reserved)
        let oldestFirst = kept.sorted()
        let removalOrder = oldestFirst.filter { !reserved.contains($0) }
            + oldestFirst.filter { reserved.contains($0) }
        for index in removalOrder.prefix(max(0, kept.count - retainedLines)) { kept.remove(index) }
        selected = kept.sorted()
        lines = selected.map { original[$0] }
    }
    let selectedBytes = lines.count < originalCount
        ? lines.reduce(0) { $0 + $1.count + 1 } : data.count
    if checkBytes, let maxBytes, selectedBytes > maxBytes {
        var keptReversed: [Int] = []
        var keptBytes = 0
        for index in selected.reversed() {
            let line = original[index]
            let lineBytes = line.count + 1
            if !keptReversed.isEmpty, keptBytes + lineBytes > byteTarget { break }
            keptReversed.append(index)
            keptBytes += lineBytes
            if keptBytes >= byteTarget { break }
        }
        selected = Array(keptReversed.reversed())
        lines = selected.map { original[$0] }
    }
    let dropped = originalCount - lines.count
    guard dropped > 0 else { return (nil, []) }
    var retained = Data()
    for line in lines {
        retained.append(line)
        retained.append(0x0A)
    }
    let kept = Set(selected)
    return (retained, original.indices.filter { !kept.contains($0) }.map { Substring(String(decoding: original[$0], as: UTF8.self)) })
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
        var selection: (retained: Data?, dropped: [Substring]?)?
        let shouldCheckLines = lineCheckStride <= 1
            || JSONLCapCheckCounter.shared.isFullCheckDueOnNextAppend(path: path, stride: lineCheckStride)
        if let beforePotentialLineCap {
            let reachesByteCeiling: Bool
            if let effectiveMaxBytes {
                let currentBytes = ((try? FileManager.default.attributesOfItem(
                    atPath: path.path
                ))?[.size] as? NSNumber)?.intValue
                reachesByteCeiling = currentBytes == nil
                    || currentBytes! + payload.count > effectiveMaxBytes
            } else {
                reachesByteCeiling = false
            }
            if shouldCheckLines || reachesByteCeiling {
                var prospective = try FileManager.default.fileExists(atPath: path.path)
                    ? Data(contentsOf: path) : Data()
                if !prospective.isEmpty, prospective.last != 0x0A { prospective.append(0x0A) }
                prospective.append(payload)
                selection = try selectJSONLRetention(
                    at: path, maxLines: shouldCheckLines ? effectiveMaxLines : nil,
                    minimumRowsPerKind: policy?.minimumRowsPerKind, trimToLines: policy?.trimToLines,
                    maxBytes: effectiveMaxBytes, trimToBytes: effectiveTrimToBytes, data: prospective)
                try await beforePotentialLineCap(selection!.dropped)
            }
        }
        try JSONLPathOwnedAppendPermit.$isInsideCappedAppend.withValue(true) {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DurableFiles.appendOwnedBytes(payload, to: path, durable: durable)
            _ = chmod(path.path, 0o600)
        }
        if lineCheckStride > 1 { JSONLCapCheckCounter.shared.recordAppend(path: path) }
        let selected = try selection ?? selectJSONLRetention(
            at: path, maxLines: shouldCheckLines ? effectiveMaxLines : nil,
            minimumRowsPerKind: policy?.minimumRowsPerKind, trimToLines: policy?.trimToLines,
            maxBytes: effectiveMaxBytes,
            trimToBytes: effectiveTrimToBytes)
        if let retained = selected.retained {
            try DurableFiles.writeDataAtomicDurable(retained, to: path)
        }
        let dropped = selected.dropped?.count ?? 0
        if dropped > 0 {
            nativeLog("%@: %@ cap dropped %d oldest line(s)",
                  logLabel, path.lastPathComponent, dropped)
        }
    }
}

public enum JSONLPathOwnedAppendError: Error, Equatable {
    case unregisteredPath(String)
    case rawAppendToPathOwnedFeed(String)
}

enum JSONLPathOwnedAppendPermit {
    @TaskLocal static var isInsideCappedAppend: Bool = false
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
