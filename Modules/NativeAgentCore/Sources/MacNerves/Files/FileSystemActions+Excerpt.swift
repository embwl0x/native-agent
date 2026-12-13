import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `FileSystemActions+Excerpt.swift` | Numbered lines and whole-source line search of one file; a position seeks its continuation and follows its lineage without rescanning |
extension FileSystemActions {
    static let excerptPageBytes = 24_000

    private struct ExcerptPosition {
        static let limit = 1 << 62
        let device: Int64
        let inode: UInt64
        let byte: Int
        let line: Int
        let size: Int
        let version: String
        init(device: Int64, inode: UInt64, byte: Int, line: Int, size: Int, version: String) {
            self.device = device; self.inode = inode; self.byte = byte; self.line = line; self.size = size; self.version = version
        }
        init?(_ text: String) {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 6, let device = Int64(parts[0]), let inode = UInt64(parts[1]),
                  let byte = Int(parts[2]), let line = Int(parts[3]), let size = Int(parts[4]),
                  0 <= line, line <= byte, byte <= size, size <= Self.limit, !parts[5].isEmpty else { return nil }
            self.init(device: device, inode: inode, byte: byte, line: line, size: size, version: String(parts[5]))
        }
        var text: String { "\(device):\(inode):\(byte):\(line):\(size):\(version)" }
    }

    private struct ExcerptScan {
        var total = 0
        var lines: [(number: Int, text: String)] = []
        var bytes = 0
        var version: String
        var size = 0
        var matches = 0
        var next: Int?
        var positionByte = 0
        var positionLine = 0
        var stopped = false
    }

    static func excerptRecordSize(_ text: String) -> Int {
        ((try? JSONValue.string(text).serialize(pretty: false).utf8.count) ?? text.utf8.count) + 64
    }

    static func fileExcerpt(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, pageBytes: Int = FileSystemActions.excerptPageBytes) -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return errResult("path is required", code: "bad_input") }
        guard let startLineRaw = safeInt(input["start_line"], default: 1),
              let maxLinesRaw = safeInt(input["max_lines"], default: 80) else {
            return errResult("start_line and max_lines must be integers", code: "bad_input")
        }
        guard startLineRaw <= ExcerptPosition.limit else {
            return errResult("start_line is beyond any readable file.", code: "bad_input")
        }
        let startLine = max(1, startLineRaw)
        let maxLines = max(1, min(maxLinesRaw, 240))
        for key in ["query", "version", "position"] {
            switch input[key] {
            case nil, .null?, .string?: break
            default: return errResult("\(key) must be a string", code: "bad_input")
            }
        }
        let query = input["query"]?.stringValue ?? ""
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let expectedVersion = input["version"]?.stringValue ?? ""
        let hasStartLine = (input["start_line"] ?? .null) != .null
        var requested: ExcerptPosition?
        var follow = false
        if let text = input["position"]?.stringValue, !text.isEmpty {
            guard let parsed = ExcerptPosition(text) else {
                return errResult("position must be copied unchanged from a previous reading's position.", code: "bad_input")
            }
            follow = expectedVersion.isEmpty && !hasStartLine
            guard follow || (parsed.version == expectedVersion && parsed.line + 1 == startLine) else {
                return errResult("""
                    Copy next unchanged: a position continues alone, or with the start_line and version the same next gave it.
                    """, code: "bad_input")
            }
            requested = parsed
        }
        if !terms.isEmpty && startLine > 1 && expectedVersion.isEmpty {
            return errResult("Continue a search with its returned start_line and version.", code: "bad_input")
        }
        let resolved = resolvePath(rawPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot)
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(resolved, allowed) {
            return errResult(
                "Path '\(resolved.path)' is outside allowed sandbox roots: \(rootsRepr(allowed))",
                code: "path_not_allowed"
            )
        }
        if isSensitiveDataPath(resolved, ctx) {
            return errResult("Path '\(resolved.path)' is under a sensitive data sub-tree.", code: "path_not_allowed")
        }
        do {
            guard let isDirectory = try readPathIsDirectory(resolved) else {
                return errResult("File not found: \(resolved.path)", code: "file_not_found", path: resolved, pathKind: "missing")
            }
            if isDirectory {
                let pattern = input["match"]?.stringValue ?? ""
                guard !pattern.isEmpty, !terms.isEmpty else {
                    return errResult("""
                        Not a file: \(resolved.path). To search the files in this folder, pass match (a file pattern such as "*.log") \
                        and query to files.read.
                        """, code: "wrong_path_kind", path: resolved, pathKind: "directory")
                }
                if ctx.readOptions.metadataOnly { return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(0)]) }
                return searchFolder(resolved, pattern: pattern, input: input, ctx)
            }
        } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: resolved) }
        catch { return errResult(error.localizedDescription, code: "read_failed") }
        let changed = errResult("""
            The file changed during this read; a consistent excerpt could not be established. Retry the selection. If it came from a \
            search, repeat that search because line positions may have moved.
            """, code: "file_changed")
        let scan: ExcerptScan
        let identity: (device: Int64, inode: UInt64)
        var from: ExcerptPosition?
        var continued = false
        do {
            let handle = try openRegularReadHandle(resolved)
            defer { try? handle.close() }
            if ctx.readOptions.metadataOnly {
                let metadata = try readFileWindow(handle: handle, path: resolved, maxBytes: 0,
                    offset: 0, expectedVersion: expectedVersion, metadataOnly: true)
                return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(Int64(metadata.totalBytes))])
            }
            var metadata = stat()
            guard unsafe fstat(handle.fileDescriptor, &metadata) == 0 else {
                throw FileReadFailure(message: "Could not inspect opened file.", code: "read_failed")
            }
            identity = (Int64(metadata.st_dev), UInt64(metadata.st_ino))
            if let requested {
                let observed = try readFileWindow(handle: handle, path: resolved, maxBytes: 0, offset: 0, expectedVersion: "", metadataOnly: true)
                let sameFile = requested.device == identity.device && requested.inode == identity.inode
                if follow {
                    continued = sameFile && (observed.totalBytes > requested.size
                        || (observed.totalBytes == requested.size && observed.version == requested.version))
                    from = continued ? requested : ExcerptPosition(device: identity.device, inode: identity.inode,
                        byte: 0, line: 0, size: observed.totalBytes, version: observed.version)
                } else {
                    guard sameFile, observed.totalBytes == requested.size, observed.version == expectedVersion else { return changed }
                    from = requested
                }
            }
            scan = try readExcerptWindow(handle: handle, path: resolved, startLine: startLine, maxLines: maxLines, terms: terms,
                expectedVersion: expectedVersion, from: from, follow: follow, pageBytes: pageBytes)
        } catch is CancellationError {
            return errResult("The read stopped before it finished.", code: "cancelled")
        } catch let failure as FileReadFailure {
            if failure.code == "file_changed" { return changed }
            return errResult(failure.message, code: failure.code, path: resolved)
        } catch {
            return errResult("could not read file", code: "read_failed")
        }
        let position = ExcerptPosition(device: identity.device, inode: identity.inode, byte: scan.positionByte,
            line: scan.positionLine, size: scan.size, version: scan.version).text
        if follow, let from {
            return followedExcerpt(scan, from: from, continued: continued, position: position,
                rawPath: rawPath, resolved: resolved, query: query, terms: terms, maxLines: maxLines)
        }
        let total = scan.total
        let startIdx = min(startLine - 1, total)
        let endIdx = min(total, startIdx + maxLines)
        let nextLine = terms.isEmpty ? (endIdx < total ? endIdx + 1 : nil) : scan.next
        var next: [String: JSONValue] = ["path": .string(rawPath), "max_lines": .int(Int64(maxLines)),
            "version": .string(scan.version), "position": .string(position)]
        if let nextLine { next["start_line"] = .int(Int64(nextLine)) }
        if !terms.isEmpty { next["query"] = .string(query) }
        var result: [String: JSONValue] = [
            "ok": .bool(true),
            "path": .string(resolved.path),
            "start_line": .int(Int64(total > 0 ? startIdx + 1 : 1)),
            "read_mode": .string("lines"),
            "status": .string("ok"),
            "end_line": .int(Int64(endIdx)),
            "total_lines": .int(Int64(total)),
            "version": .string(scan.version),
            "position": .string(position),
            "truncated": .bool(nextLine != nil),
            "has_more": .bool(nextLine != nil),
            "next": nextLine != nil ? .object(next) : .null,
        ]
        if terms.isEmpty {
            result["excerpt"] = .string(scan.lines.map { "\($0.number): \($0.text)" }.joined(separator: "\n"))
        } else {
            result["query"] = .string(query)
            result["records"] = .array(scan.lines.map { .object(["line": .int(Int64($0.number)), "text": .string($0.text)]) })
            result["start_line"] = scan.lines.first.map { .int(Int64($0.number)) } ?? .null
            result["end_line"] = scan.lines.last.map { .int(Int64($0.number)) } ?? .null
            var coverage: [String: JSONValue] = ["searched_bytes": .int(Int64(scan.bytes)),
                "searched_lines": .int(Int64(total)), "matching_lines": .int(Int64(scan.matches)), "complete": .bool(true)]
            if let from {
                coverage["from_byte"] = .int(Int64(from.byte))
                coverage["from_line"] = .int(Int64(from.line + 1))
                coverage["scope"] = .string("This page starts at the line in from_line; searched_bytes and matching_lines count from there to the end.")
            }
            result["coverage"] = .object(coverage)
        }
        return .object(result)
    }

    private static func followedExcerpt(_ scan: ExcerptScan, from: ExcerptPosition, continued: Bool, position: String, rawPath: String,
        resolved: URL, query: String, terms: [String], maxLines: Int) -> JSONValue {
        var next: [String: JSONValue] = ["path": .string(rawPath), "max_lines": .int(Int64(maxLines)), "position": .string(position)]
        if !terms.isEmpty { next["query"] = .string(query) }
        var result: [String: JSONValue] = [
            "ok": .bool(true),
            "path": .string(resolved.path),
            "read_mode": .string("lines"),
            "status": .string("ok"),
            "version": .string(scan.version),
            "position": .string(position),
            "lineage": .string(continued ? "continued" : "broken"),
            "from_line": .int(Int64(from.line + 1)),
            "start_line": scan.lines.first.map { .int(Int64($0.number)) } ?? .null,
            "end_line": scan.lines.last.map { .int(Int64($0.number)) } ?? .null,
            "truncated": .bool(scan.stopped),
            "has_more": .bool(scan.stopped),
            "next": scan.stopped ? .object(next) : .null,
        ]
        if !continued {
            result["lineage_note"] = .string("""
                The file was replaced, shrank or was rewritten since that position; this reading starts at its beginning.
                """)
        }
        if terms.isEmpty {
            result["excerpt"] = .string(scan.lines.map { "\($0.number): \($0.text)" }.joined(separator: "\n"))
        } else {
            result["query"] = .string(query)
            result["records"] = .array(scan.lines.map { .object(["line": .int(Int64($0.number)), "text": .string($0.text)]) })
            result["coverage"] = .object(["from_byte": .int(Int64(from.byte)), "searched_bytes": .int(Int64(scan.bytes)),
                "matching_lines": .int(Int64(scan.matches)), "complete": .bool(!scan.stopped),
                "scope": .string("Complete lines after the position; a last line still being written waits for the next reading.")])
        }
        return .object(result)
    }

    private static func readExcerptWindow(
        handle: FileHandle, path: URL, startLine: Int, maxLines: Int, terms: [String], expectedVersion: String,
        from: ExcerptPosition?, follow: Bool, pageBytes: Int
    ) throws -> ExcerptScan {
        let firstByte = from?.byte ?? 0
        var scan = ExcerptScan(version: expectedVersion)
        scan.total = from?.line ?? 0
        scan.positionByte = firstByte
        scan.positionLine = scan.total
        let windowEnd = startLine - 1 + maxLines
        var offset = firstByte
        var byte = firstByte
        var current = ""
        var currentBytes = 0
        var currentHasContent = false
        var previousWasCR = false
        var retainedBytes = 0
        if firstByte > 0 {
            let before = try readFileWindow(handle: handle, path: path, maxBytes: 1, offset: firstByte - 1,
                expectedVersion: scan.version, preserveInvalidUTF8: true)
            previousWasCR = before.data.first == 0x0D
        }
        func selected() -> Bool {
            follow ? scan.lines.count < maxLines : scan.total >= startLine - 1 && scan.total - (startLine - 1) < maxLines
        }
        func finishLine(complete: Bool) throws {
            var advances = complete
            if terms.isEmpty {
                let taken = selected()
                if taken { scan.lines.append((scan.total + 1, current)) }
                advances = complete && (follow ? taken : scan.total < windowEnd)
                if follow && !taken && complete { scan.stopped = true }
            } else if terms.allSatisfy({ current.localizedCaseInsensitiveContains($0) }) {
                scan.matches += 1
                if scan.total >= startLine - 1 && scan.next == nil {
                    let size = excerptRecordSize(current)
                    if scan.lines.count >= maxLines || retainedBytes + size > pageBytes {
                        guard !scan.lines.isEmpty else {
                            throw FileReadFailure(
                                message: "Matching line \(scan.total + 1) exceeds one search page. Read that record with files.read byte windows.",
                                code: "excerpt_too_large")
                        }
                        scan.next = scan.total + 1
                        if follow { scan.stopped = true }
                    } else {
                        scan.lines.append((scan.total + 1, current))
                        retainedBytes += size
                    }
                }
            }
            if !terms.isEmpty && scan.next != nil { advances = false }
            if advances {
                scan.positionByte = byte
                scan.positionLine = scan.total + 1
            }
            scan.total += 1
            current = ""
            currentBytes = 0
            currentHasContent = false
        }
        scanning: while true {
            try Task.checkCancellation()
            let chunk = try readFileWindow(
                handle: handle, path: path, maxBytes: 65_536,
                offset: offset, expectedVersion: scan.version
            )
            guard String(data: chunk.data, encoding: .utf8) != nil else {
                throw FileReadFailure(
                    message: "This excerpt contains invalid UTF-8. Request files.read with raw:true for exact bytes as base64.", code: "invalid_utf8")
            }
            if !terms.isEmpty, chunk.data.contains(0) {
                throw FileReadFailure(
                    message: "query searches plain text only. Request files.read with raw:true for exact bytes as base64.", code: "binary_file")
            }
            scan.version = chunk.version
            scan.size = chunk.totalBytes
            for scalar in String(decoding: chunk.data, as: UTF8.self).unicodeScalars {
                byte += scalar.utf8.count
                if byte == 3 && scalar.value == 0xFEFF { continue }
                if previousWasCR && scalar.value == 0x0A {
                    previousWasCR = false
                    if scan.positionByte == byte - 1 { scan.positionByte = byte }
                    continue
                }
                previousWasCR = scalar.value == 0x0D
                switch scalar.value {
                case 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029:
                    try finishLine(complete: true)
                    if scan.stopped { break scanning }
                default:
                    currentHasContent = true
                    if !terms.isEmpty || selected() {
                        currentBytes += scalar.utf8.count
                        guard currentBytes <= 1_048_576 else {
                            throw FileReadFailure(
                                message: "Line \(scan.total + 1) exceeds 1 MiB of text. Read that record with files.read byte windows.",
                                code: "excerpt_too_large")
                        }
                        if terms.isEmpty { retainedBytes += scalar.utf8.count }
                        guard retainedBytes <= 1_048_576 else {
                            throw FileReadFailure(
                                message: """
                                    Requested excerpt exceeds 1 MiB of text. Narrow max_lines, or use files.read byte windows and its returned next \
                                    arguments for a very long line.
                                    """,
                                code: "excerpt_too_large"
                            )
                        }
                        current.unicodeScalars.append(scalar)
                    }
                }
            }
            offset += chunk.data.count
            if offset >= chunk.totalBytes { break }
            guard !chunk.data.isEmpty else {
                throw FileReadFailure(message: "File ended before its measured size; retry the read.", code: "file_changed")
            }
        }
        if currentHasContent && !follow { try finishLine(complete: false) }
        scan.bytes = byte - firstByte
        return scan
    }
}
