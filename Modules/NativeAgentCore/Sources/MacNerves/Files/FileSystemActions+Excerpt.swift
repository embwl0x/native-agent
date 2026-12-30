import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `FileSystemActions+Excerpt.swift` | Numbered lines, the last complete lines and whole-source line search of one file; a position seeks its continuation and follows its lineage without rescanning |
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
        var search: LineSearch?
        var positionByte = 0
        var positionLine = 0
        var stopped = false
        var starts: [Int] = []
    }

    static func excerptRecordSize(_ text: String) -> Int {
        ((try? JSONValue.string(text).serialize(pretty: false).utf8.count) ?? text.utf8.count) + 64
    }

    static func excerptLines(_ input: [String: JSONValue], _ reach: Reach) -> Int {
        let asked = (input["max_lines"] ?? .null) == .null ? nil : safeInt(input["max_lines"], default: 80)
        return reach.rows(input["tail"] == .bool(true) ? asked ?? 80 : asked, usual: 80, most: 240)
    }

    package static func fileExcerpt(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, pageBytes: Int? = nil,
        reader: VisionKitTextRecognizer = .init(), within folder: URL? = nil,
        held: HeldLines? = nil) async -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return errResult("path is required", code: "bad_input") }
        guard let startLineRaw = safeInt(input["start_line"], default: 1),
              safeInt(input["max_lines"], default: 80) != nil else {
            return errResult("start_line and max_lines must be integers", code: "bad_input")
        }
        guard startLineRaw <= ExcerptPosition.limit else {
            return errResult("start_line is beyond any readable file.", code: "bad_input")
        }
        let reach = ctx.turn?.reach ?? .mind, maxLines = excerptLines(input, reach)
        for key in ["query", "version", "position"] {
            switch input[key] {
            case nil, .null?, .string?: break
            default: return errResult("\(key) must be a string", code: "bad_input")
            }
        }
        let query = input["query"]?.stringValue ?? ""
        let asking = !query.allSatisfy(\.isWhitespace)
        let resolved = resolvePath(rawPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot)
        if let folder, NativeAgentWorkspaceRoot.relativePath(resolved.path, under: folder.path) == nil {
            return errResult("This entry leads outside the folder.", code: "outside_folder")
        }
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
        if let refusal = readingOff(resolved, ctx) { return refusal }
        do {
            guard let isDirectory = try readPathIsDirectory(resolved) else {
                return errResult("File not found: \(resolved.path)", code: "file_not_found", path: resolved, pathKind: "missing")
            }
            if isDirectory {
                let pattern = input["match"]?.stringValue ?? ""
                guard !pattern.isEmpty, asking else {
                    return errResult("""
                        Not a file: \(resolved.path). To search the files in this folder, pass match (a file pattern such as "*.log") \
                        and query to files.read.
                        """, code: "wrong_path_kind", path: resolved, pathKind: "directory")
                }
                if ctx.readOptions.metadataOnly { return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(0)]) }
                return await searchFolder(resolved, pattern: pattern, input: input, ctx, reader: reader)
            }
        } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: resolved) }
        catch { return errResult(error.localizedDescription, code: "read_failed") }
        if input["after"]?.stringValue?.isEmpty == false {
            return errResult("That folder search now points to a file.", code: "continuation_unavailable")
        }
        let tail = input["tail"] == .bool(true)
        let kind = MacDocumentRead.fileKind(resolved.path)
        if kind == .pdf || kind == .word {
            if tail { return errResult("tail needs a plain text file.", code: "bad_input") }
            do {
                let handle = try openRegularReadHandle(resolved)
                defer { try? handle.close() }
                return await document(resolved, kind: kind, input: input, ctx: ctx, handle: handle, reader: reader, pageBytes: pageBytes,
                                      held: held)
            } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: resolved) }
            catch { return errResult(error.localizedDescription, code: "read_failed") }
        }
        return await textExcerpt(resolved, rawPath: rawPath, input: input, ctx, inFolder: folder != nil, query: query, asking: asking,
            startLine: max(1, startLineRaw), maxLines: maxLines, tail: tail, reach: reach, pageBytes: pageBytes, held: held)
    }

    private static func textExcerpt(_ resolved: URL, rawPath: String, input: [String: JSONValue], _ ctx: ConnectorActionContext,
                                    inFolder: Bool, query: String, asking: Bool, startLine: Int, maxLines: Int, tail: Bool,
                                    reach: Reach, pageBytes: Int?, held: HeldLines?) async -> JSONValue {
        var startLine = startLine
        var expectedVersion = input["version"]?.stringValue ?? ""
        let hasStartLine = (input["start_line"] ?? .null) != .null
        var requested: ExcerptPosition?
        var follow = false
        if let text = input["position"]?.stringValue, !text.isEmpty, !ctx.readOptions.metadataOnly {
            guard let parsed = ExcerptPosition(text) else {
                return errResult("position must be copied unchanged from a previous reading's position.", code: "bad_input")
            }
            if inFolder, expectedVersion.isEmpty, !hasStartLine {
                expectedVersion = parsed.version
                startLine = parsed.line + 1
            }
            follow = !inFolder && expectedVersion.isEmpty && !hasStartLine
            guard follow || (parsed.version == expectedVersion && parsed.line + 1 == startLine) else {
                return errResult("""
                    Copy next unchanged: a position continues alone, or with the start_line and version the same next gave it.
                    """, code: "bad_input")
            }
            requested = parsed
        }
        if asking && startLine > 1 && expectedVersion.isEmpty {
            return errResult("Continue a search with its returned start_line and version.", code: "bad_input")
        }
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
            let room = pageBytes ?? reach.bytes(excerptPageBytes)
            var tailEnd: Int?
            if tail {
                let count = try readExcerptWindow(handle: handle, path: resolved, startLine: 1, maxLines: maxLines, query: nil,
                    expectedVersion: expectedVersion, from: nil, follow: false, pageBytes: room, endsAtPage: false, countingTail: true)
                tailEnd = count.positionByte
                let skipped = count.total - count.starts.count
                let start = count.starts.isEmpty ? 0 : count.starts[count.total % count.starts.count]
                from = ExcerptPosition(device: identity.device, inode: identity.inode, byte: start, line: skipped,
                    size: count.size, version: count.version)
                expectedVersion = count.version
                startLine = skipped + 1
            }
            scan = try readExcerptWindow(handle: handle, path: resolved, startLine: startLine, maxLines: maxLines, query: asking ? query : nil,
                expectedVersion: expectedVersion, from: from, follow: follow || tail, pageBytes: room, endsAtPage: reach.isCode, tailEnd: tailEnd)
            if tail, scan.stopped {
                return errResult("The last lines exceed one page. Reduce max_lines.", code: "excerpt_too_large")
            }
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
            var reading = followed(scan, from: from, continued: continued, position: position,
                rawPath: rawPath, resolved: resolved, query: query, maxLines: maxLines)
            do { try await scan.search?.suggest(in: &reading, ctx.readOptions.search, held: held) }
            catch { return errResult("I stopped searching.", code: "cancelled") }
            return reading.read
        }
        let total = scan.total
        let startIdx = min(startLine - 1, total)
        let endIdx = scan.lines.last?.number ?? total
        let nextLine = !asking ? (endIdx < total ? endIdx + 1 : nil) : scan.search?.resume?.record.line
        var next: [String: JSONValue] = ["path": .string(rawPath), "max_lines": .int(Int64(maxLines)),
            "version": .string(scan.version), "position": .string(position)]
        if let nextLine { next["start_line"] = .int(Int64(nextLine)) }
        if asking { next["query"] = .string(query) }
        var reading = lines(scan, in: resolved, position: position, query: query)
        reading.totalLines = total
        reading.truncated = nextLine != nil
        reading.hasMore = nextLine != nil
        reading.next = nextLine != nil ? .object(next) : nil
        if !asking {
            reading.startLine = total > 0 ? startIdx + 1 : 1
            reading.endLine = endIdx
        } else {
            let skipped = from?.line ?? startIdx
            var coverage: [String: JSONValue] = ["searched_bytes": .int(Int64(scan.bytes)),
                "searched_lines": .int(Int64(total - skipped)), "matching_lines": .int(Int64(scan.search?.matches ?? 0)), "complete": .bool(true)]
            if let from { coverage["from_byte"] = .int(Int64(from.byte)) }
            if skipped > 0 {
                coverage["from_line"] = .int(Int64(skipped + 1))
                coverage["scope"] = .string("This page starts at the line in from_line; searched_lines and matching_lines count from there to the end.")
            }
            reading.coverage = .object(coverage)
            do { try await scan.search?.suggest(in: &reading, ctx.readOptions.search, held: held) }
            catch { return errResult("I stopped searching.", code: "cancelled") }
        }
        return reading.read
    }

    private static func lines(_ scan: ExcerptScan, in file: URL, position: String, query: String) -> FileReading {
        var reading = FileReading(file, readMode: "lines")
        reading.version = scan.version
        reading.position = position
        reading.startLine = scan.lines.first?.number
        reading.endLine = scan.lines.last?.number
        if let search = scan.search {
            reading.query = query
            reading.records = search.records
            reading.startLine = search.records.first?.line
            reading.endLine = search.records.last?.line
        } else {
            reading.excerpt = scan.lines.map { "\($0.number): \($0.text)" }.joined(separator: "\n")
        }
        return reading
    }

    private static func followed(_ scan: ExcerptScan, from: ExcerptPosition, continued: Bool, position: String, rawPath: String,
        resolved: URL, query: String, maxLines: Int) -> FileReading {
        let asking = scan.search != nil
        var next: [String: JSONValue] = ["path": .string(rawPath), "max_lines": .int(Int64(maxLines)), "position": .string(position)]
        if asking { next["query"] = .string(query) }
        var reading = lines(scan, in: resolved, position: position, query: query)
        reading.lineage = continued ? "continued" : "broken"
        reading.fromLine = from.line + 1
        reading.truncated = scan.stopped
        reading.hasMore = scan.stopped
        reading.next = scan.stopped ? .object(next) : nil
        if !continued {
            reading.lineageNote = "The file was replaced, shrank or was rewritten since that position; this reading starts at its beginning."
        }
        if asking {
            reading.coverage = .object(["from_byte": .int(Int64(from.byte)), "searched_bytes": .int(Int64(scan.bytes)),
                "matching_lines": .int(Int64(scan.search?.matches ?? 0)), "complete": .bool(!scan.stopped),
                "scope": .string("Complete lines after the position; a last line still being written waits for the next reading.")])
        }
        return reading
    }

    private static func readExcerptWindow(
        handle: FileHandle, path: URL, startLine: Int, maxLines: Int, query: String?, expectedVersion: String,
        from: ExcerptPosition?, follow: Bool, pageBytes: Int, endsAtPage: Bool, countingTail: Bool = false, tailEnd: Int? = nil
    ) throws -> ExcerptScan {
        let asking = query != nil
        let firstByte = from?.byte ?? 0
        var scan = ExcerptScan(version: expectedVersion)
        scan.search = query.map { LineSearch($0, limit: maxLines, room: pageBytes) }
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
        var full = false
        if firstByte > 0 {
            let before = try readFileWindow(handle: handle, path: path, maxBytes: 1, offset: firstByte - 1,
                expectedVersion: scan.version, preserveInvalidUTF8: true)
            previousWasCR = before.data.first == 0x0D
        }
        func selected() -> Bool {
            !countingTail && !full && (follow ? scan.lines.count < maxLines : scan.total >= startLine - 1 && scan.total - (startLine - 1) < maxLines)
        }
        func finishLine(complete: Bool) throws {
            var advances = complete
            if countingTail {
                if scan.starts.count < maxLines { scan.starts.append(scan.positionByte) }
                else { scan.starts[scan.total % maxLines] = scan.positionByte }
            } else if !asking {
                if endsAtPage, selected() {
                    let size = excerptRecordSize(current)
                    full = !scan.lines.isEmpty && retainedBytes + size > pageBytes
                    if !full { retainedBytes += size }
                }
                let taken = selected()
                if taken { scan.lines.append((scan.total + 1, current)) }
                advances = complete && !full && (follow ? taken : scan.total < windowEnd)
                if follow && !taken && complete { scan.stopped = true }
            } else if scan.total >= startLine - 1 {
                let record = FileReading.Line(line: scan.total + 1, text: current), at = scan.positionByte
                try scan.search?.read(record, byte: at)
                if follow, scan.search?.resume != nil { scan.stopped = true }
            }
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
            let text = try windowText(chunk.data)
            if countingTail || asking, chunk.data.contains(0) {
                throw FileReadFailure(
                    message: "I can search or read last lines only in plain text. Request files.read with raw:true for exact bytes as base64.", code: "binary_file")
            }
            scan.version = chunk.version
            scan.size = chunk.totalBytes
            for scalar in text.unicodeScalars {
                if byte == tailEnd { break scanning }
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
                    if asking || selected() {
                        currentBytes += scalar.utf8.count
                        guard currentBytes <= 1_048_576 else {
                            throw FileReadFailure(
                                message: "Line \(scan.total + 1) exceeds 1 MiB of text. Read that record with files.read byte windows.",
                                code: "excerpt_too_large")
                        }
                        if !asking, !endsAtPage { retainedBytes += scalar.utf8.count }
                        guard endsAtPage || retainedBytes <= 1_048_576 else {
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
        if currentHasContent && !follow && !countingTail { try finishLine(complete: false) }
        if asking {
            if let resume = scan.search?.resume {
                scan.positionByte = resume.byte
                scan.positionLine = resume.record.line - 1
            }
            _ = try readFileWindow(handle: handle, path: path, maxBytes: 0, offset: 0, expectedVersion: scan.version, metadataOnly: true)
        }
        scan.bytes = byte - firstByte
        return scan
    }
}
