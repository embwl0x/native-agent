import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `FileSystemActions+Grep.swift` | Descriptor-confined repository search and bounded match framing |

let connectorGrepMaxResults = 50

extension FileSystemActions {

    static func grep(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let pattern = (input["pattern"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern.isEmpty { return errResult("pattern is required", code: "bad_input") }
        let rawMr = input["max_results"]
        guard let parsedMr = safeInt(rawMr, default: connectorGrepMaxResults) else {
            return errResult("max_results must be an integer, got \(jsonRepr(rawMr))", code: "bad_input")
        }
        let maxResults = min(parsedMr, connectorGrepMaxResults)
        let sliceCount = max(0, maxResults)

        let rawPathField = input["path"]?.stringValue ?? ""
        let rawSearchPath = rawPathField.isEmpty ? "." : rawPathField
        let searchPath = resolvePath(rawSearchPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot)

        if let refusal = grepPathRefusal(searchPath, ctx) { return refusal }

        var searchTarget = searchPath.path
        var spawnDirectory: URL? = nil
        var fileDisplayPath: String? = nil
        let inheritedChildDescriptor: Int32 = 3
        var cwdFD: Int32 = -1
        var searchFD: Int32 = -1
        defer {
            if cwdFD >= 0 { _ = Darwin.close(cwdFD) }
            if searchFD >= 0 { _ = Darwin.close(searchFD) }
        }
        if let refusal = prepareGrepTarget(searchPath, inheritedChildDescriptor: inheritedChildDescriptor,
            cwdFD: &cwdFD, searchFD: &searchFD, searchTarget: &searchTarget, spawnDirectory: &spawnDirectory,
            fileDisplayPath: &fileDisplayPath) {
            return refusal
        }
        return runVerifiedGrep(pattern: pattern, maxResults: maxResults, sliceCount: sliceCount, searchPath: searchPath,
            searchTarget: searchTarget, spawnDirectory: spawnDirectory, fileDisplayPath: fileDisplayPath,
            cwdFD: cwdFD, searchFD: searchFD, inheritedChildDescriptor: inheritedChildDescriptor, ctx: ctx)
    }

    private static func grepPathRefusal(_ searchPath: URL, _ ctx: ConnectorActionContext) -> JSONValue? {
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(searchPath, allowed) {
            return errResult(
                "Path '\(searchPath.path)' is outside sandbox roots: \(rootsRepr(allowed))",
                code: "path_not_allowed"
            )
        }
        if isSensitiveDataPath(searchPath, ctx) {
            return errResult(
                "Path '\(searchPath.path)' is under a sensitive data sub-tree (OAuth tokens, "
                + "pairing secrets, provider credentials, trust policy). "
                + "Use the app's own actions for this data instead.",
                code: "path_not_allowed"
            )
        }
        return nil
    }

    private static func prepareGrepTarget(_ searchPath: URL, inheritedChildDescriptor: Int32, cwdFD: inout Int32, searchFD: inout Int32,
        searchTarget: inout String, spawnDirectory: inout URL?, fileDisplayPath: inout String?) -> JSONValue? {
        do {
            let parent = try VerifiedPath.openParent(of: searchPath)
            // Defer already owns the descriptor, including when openFinal throws.
            cwdFD = parent.fd
            // The final component also needs O_NOFOLLOW so every authorized path component resists a swap.
            let finalFD = try VerifiedPath.openFinal(parent, flags: O_RDONLY | O_NONBLOCK)
            var metadata = stat()
            guard unsafe fstat(finalFD, &metadata) == 0 else {
                _ = Darwin.close(finalFD)
                return errResult(
                    "The authorized path could not be verified before the search.",
                    code: "path_not_allowed"
                )
            }
            switch metadata.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR):
                // Transfer the verified directory to the deferred owner before any later throw.
                _ = Darwin.close(cwdFD)
                cwdFD = finalFD
                searchTarget = "."
                spawnDirectory = searchPath
            case mode_t(S_IFREG):
                // Pass the held vnode through /dev/fd so the child cannot resolve a different pathname.
                searchFD = finalFD
                searchTarget = "/dev/fd/\(inheritedChildDescriptor)"
                fileDisplayPath = searchPath.path
            default:
                // Refuse FIFOs, sockets and devices rather than reopening a name that could block or be swapped.
                _ = Darwin.close(finalFD)
                return errResult(
                    "Only a directory or a regular file can be searched.",
                    code: "path_not_allowed"
                )
            }
        } catch let failure as VerifiedPath.Failure {
            return errResult(failure.message, code: failure.code, path: searchPath)
        } catch {
            return errResult(
                "The authorized path could not be verified before the search.",
                code: "path_not_allowed"
            )
        }
        return nil
    }

    private static func runVerifiedGrep(pattern: String, maxResults: Int, sliceCount: Int, searchPath: URL, searchTarget: String,
        spawnDirectory: URL?, fileDisplayPath: String?, cwdFD: Int32, searchFD: Int32, inheritedChildDescriptor: Int32,
        ctx: ConnectorActionContext) -> JSONValue {
        let launch = "/usr/bin/grep"
        guard FileManager.default.isExecutableFile(atPath: launch) else {
            return errResult(
                "The macOS search tool /usr/bin/grep is unavailable. Repair the macOS installation before searching files.", code: "grep_unavailable")
        }
        // Treat patterns as data, never options; NUL framing protects sensitive-path checks for arbitrary filenames. macOS grep -p refuses symlink traversal;
        // -I and --devices=skip avoid binary files and devices. Pin the environment to remove GREP_OPTIONS and match bytes so one invalid UTF-8 line cannot
        // hide valid siblings. Read a verified /dev/fd file directly: recursive -p would refuse that descriptor symlink.
        var traversal: [String] = []
        if fileDisplayPath == nil {
            traversal = ["-r", "-p"] + [".git", ".build", "DerivedData*", "node_modules"].flatMap {
                ["--exclude-dir=\($0)", "--exclude-dir=*/\($0)"]
            }
            if let repository = enclosingRepository(searchPath) {
                switch grepIgnoreArguments(at: repository) {
                case .success(let exclusions): traversal += exclusions
                case .failure(let failure): return errResult(failure.message, code: failure.code)
                }
            }
        }
        let args = traversal + [
            "-I", "-H", "-n", "-E", "--null", "--devices=skip",
            "-m", String(maxResults), "-e", pattern, "--", searchTarget,
        ]
        let environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

        // -m bounds each file, not recursive output; also bound pipe capture and presentation.
        let captureLimit = 1_048_576
        let searchDeadline: TimeInterval = 30
        let run = runProcess(
            launch, args, cwdDescriptor: cwdFD,
            inheritDescriptor: searchFD >= 0
                ? (source: searchFD, target: inheritedChildDescriptor) : nil,
            timeout: searchDeadline, environment: environment, captureByteLimit: captureLimit, captureAsBytes: true
        )
        return grepReceipt(run, pattern: pattern, sliceCount: sliceCount, searchPath: searchPath, searchTarget: searchTarget,
            spawnDirectory: spawnDirectory, fileDisplayPath: fileDisplayPath, captureLimit: captureLimit, searchDeadline: searchDeadline, ctx: ctx)
    }

    private static func grepReceipt(_ run: FileSystemProcessRunResult, pattern: String, sliceCount: Int, searchPath: URL, searchTarget: String,
        spawnDirectory: URL?, fileDisplayPath: String?, captureLimit: Int, searchDeadline: TimeInterval, ctx: ConnectorActionContext) -> JSONValue {
        if !run.launched { return errResult("Could not start /usr/bin/grep: \(run.stderr)", code: "grep_error") }
        guard let raw = run.rawOutput else {
            return errResult("Search capture did not return its requested bytes; search coverage is unknown.", code: "grep_error")
        }
        var gaps: [JSONValue] = []
        var gapCount = 0
        func gap(_ fields: [String: JSONValue]) {
            gapCount += 1
            if gaps.count < connectorGrepMaxResults { gaps.append(.object(fields)) }
        }
        func displayPath(_ recordPath: String) -> String? {
            let path: String
            if let display = fileDisplayPath {
                guard recordPath == searchTarget else { return nil }
                path = display
            } else if let directory = spawnDirectory, !recordPath.hasPrefix("/") {
                let relative = recordPath.hasPrefix("./") ? String(recordPath.dropFirst(2)) : recordPath
                path = relative == "." ? directory.path : directory.path + "/" + relative
            } else {
                path = recordPath
            }
            guard path.hasPrefix("/"), !isSensitiveDataPath(URL(fileURLWithPath: path), ctx) else { return nil }
            return path
        }
        // Filenames can contain newlines and colons; judge the entire NUL-delimited path before exposing matches or gaps.
        let admitted = grepMatchRecords(raw.stdout, capped: run.stdoutTruncated || run.timedOut).compactMap { record -> String? in
            guard let pathBytes = record.path, let recordPath = String(data: pathBytes, encoding: .utf8),
                  !recordPath.isEmpty else {
                gap(["code": .string("unreadable_match_path"),
                     "capture_byte_offset": .int(Int64(record.offset)),
                     "message": .string("Match filename is incomplete or not valid UTF-8; this record is unavailable.")])
                return nil
            }
            guard let path = displayPath(recordPath) else { return nil }
            var detail: [String: JSONValue] = ["path": .string(path), "capture_byte_offset": .int(Int64(record.offset))]
            guard let colon = record.body.firstIndex(of: 58), colon != record.body.startIndex,
                  record.body[..<colon].allSatisfy({ (48...57).contains($0) }) else {
                detail["code"] = .string("unreadable_match_record")
                detail["message"] = .string("The match's line number is unavailable; this record is omitted.")
                gap(detail)
                return nil
            }
            let line = String(decoding: record.body[..<colon], as: UTF8.self) // ASCII validation makes strict text conversion safe.
            detail["line"] = .string(line)
            var text = Data(record.body[record.body.index(after: colon)...])
            let dropped = record.partial ? grepIncompleteUTF8SuffixCount(text) : 0
            if dropped > 0 { text.removeLast(dropped) }
            guard let decoded = String(data: text, encoding: .utf8) else {
                detail["code"] = .string("invalid_utf8")
                detail["message"] = .string("This matched line is not valid UTF-8; its text is unavailable.")
                gap(detail)
                return nil
            }
            if record.partial {
                detail["code"] = .string("capture_cut_line")
                detail["dropped_trailing_utf8_bytes"] = .int(Int64(dropped))
                detail["message"] = .string("Capture ended inside this line; output retains only its captured text through the last complete character.")
                gap(detail)
            }
            return path + ":" + line + ":" + decoded
        }
        let hasPathDiagnostic = recordGrepDiagnostics(raw.stderr, stderrTruncated: run.stderrTruncated, searchTarget: searchTarget,
            displayPath: displayPath, gap: gap)
        if run.captureReadFailed {
            gap(["code": .string("search_output_read_incomplete"),
                 "message": .string("The search's output could not be read completely; matches shown may be missing some.")])
        }
        if run.stderrTruncated {
            gap(["code": .string("search_diagnostic_capture_cut"),
                 "message": .string("Search diagnostic capture was capped; further path failures may be unavailable.")])
        }
        if run.timedOut {
            gap(["code": .string("search_timed_out"),
                 "deadline_seconds": .int(Int64(searchDeadline)),
                 "message": .string("""
                     Search reached its \(Int(searchDeadline))-second deadline; these are only the matches captured before it stopped. Narrow the \
                     path or pattern; no matches does not establish absence.
                     """)])
        }
        // Exit 0 proves matches; exit 1 without stderr proves none; exit 2 retains matches and item-scoped gaps. Judge raw stdout first so decoding or
        // filtering cannot turn unavailable matches into whole-search failure.
        let failure: String? = run.timedOut || run.status == 0 || (run.status == 1 && raw.stderr.isEmpty)
            ? nil : "grep exited with status \(run.status); search coverage is incomplete."
        if let failure {
            if raw.stdout.isEmpty && !hasPathDiagnostic {
                let diagnostic = String(data: raw.stderr, encoding: .utf8)
                    ?? "Search diagnostic is not valid UTF-8; its text is unavailable."
                return errResult(failure + "\n" + diagnostic, code: "grep_error")
            }
            gap(["code": .string("search_incomplete"), "message": .string(failure),
                 "exit_status": .int(Int64(run.status))])
        }
        let lines = Array(admitted.prefix(sliceCount))
        let selectedText = lines.joined(separator: "\n")
        let outputClipped = selectedText.count > connectorResultMaxChars
        let output = outputClipped
            ? String(selectedText.prefix(connectorResultMaxChars)) + "\n[match output truncated]"
            : selectedText
        // -m is per-file and presentation is global; hitting either bound cannot establish the total. Counts exclude filtered sensitive paths.
        let limitReached = sliceCount == 0 || admitted.count >= sliceCount
        let omittedObserved = max(0, admitted.count - lines.count)
        var result: [String: JSONValue] = [
            "ok": .bool(true),
            "pattern": .string(pattern),
            "status": .string(run.timedOut || failure != nil ? "partial" : "ok"),
            "timed_out": .bool(run.timedOut),
            "deadline_seconds": .int(Int64(searchDeadline)),
            "path": .string(searchPath.path),
            "matches": .int(Int64(lines.count)),
            "output": .string(output),
            "coverage": .object([
                "complete": .bool(!limitReached && !outputClipped && !run.stdoutTruncated && gapCount == 0),
                "scope": .string("""
                    Byte-based POSIX extended-regex matches from macOS grep, admitted by the path policy. Recursive searches skip .git, .build, \
                    DerivedData*, node_modules and supported repository-root .gitignore basename globs. Anchored/path-specific, escaped and \
                    nested ignore rules are not applied; hidden files otherwise remain searchable. Binary files, devices and recursive symlinks \
                    are skipped. Explicit files are searched regardless of ignore rules.
                    """),
                "matches_are_total": .bool(!limitReached && !outputClipped && !run.stdoutTruncated && gapCount == 0),
                "observed_matches_lower_bound": .int(Int64(admitted.count)),
                "omitted_observed_matches": .int(Int64(omittedObserved)),
                "match_limit_reached": .bool(limitReached),
                "output_truncated": .bool(outputClipped),
                "output_character_limit": .int(Int64(connectorResultMaxChars)),
                "capture_truncated": .bool(run.stdoutTruncated),
                "capture_byte_limit": .int(Int64(captureLimit)),
                "gap_count": .int(Int64(gapCount)),
                "gaps_omitted": .int(Int64(gapCount - gaps.count)),
            ]),
            "gaps": .array(gaps),
        ]
        if limitReached || outputClipped || run.stdoutTruncated || gapCount > 0 {
            result["coverage_note"] = .string("""
                Matches is the selected line count, not the total number of occurrences. More evidence may be omitted; narrow path/pattern \
                or raise max_results up to 50. Read an identified file with file_excerpt for surrounding lines. Do not infer absence from \
                this limited result.
                """)
        }
        return .object(result)
    }

    private static func recordGrepDiagnostics(_ stderr: Data, stderrTruncated: Bool, searchTarget: String,
        displayPath: (String) -> String?, gap: ([String: JSONValue]) -> Void) -> Bool {
        // BSD diagnostics use grep: path: reason in the fixed C locale; split at the last colon-space. Preserve embedded filename LFs; name undecodable or cut
        // diagnostics by byte offset without inventing a path.
        let diagnosticBoundary = Data("\ngrep: ".utf8)
        var remainingDiagnostics = stderr[...]
        var hasPathDiagnostic = false
        while !remainingDiagnostics.isEmpty {
            let offset = remainingDiagnostics.startIndex
            let end = remainingDiagnostics.range(of: diagnosticBoundary)?.lowerBound ?? remainingDiagnostics.endIndex
            var row = remainingDiagnostics[..<end]
            let cut = end == remainingDiagnostics.endIndex && stderrTruncated && row.last != 10
            remainingDiagnostics = end == remainingDiagnostics.endIndex
                ? remainingDiagnostics[end...] : remainingDiagnostics[remainingDiagnostics.index(after: end)...]
            if row.last == 10 { row = row.dropLast() }
            if row.isEmpty { continue }
            var detail: [String: JSONValue] = ["code": .string("search_diagnostic"),
                "capture_byte_offset": .int(Int64(offset))]
            if cut {
                detail["message"] = .string("Search diagnostic was capped; its full path and reason are unavailable.")
            } else if let diagnostic = String(data: Data(row), encoding: .utf8) {
                let body = diagnostic.hasPrefix("grep: ") ? String(diagnostic.dropFirst(6)) : diagnostic
                if diagnostic.hasPrefix("grep: "), let separator = body.range(of: ": ", options: .backwards) {
                    let recordPath = String(body[..<separator.lowerBound])
                    if recordPath.hasPrefix("./") || recordPath.hasPrefix("/") || recordPath == searchTarget {
                        hasPathDiagnostic = true
                        guard let path = displayPath(recordPath) else { continue }
                        detail["code"] = .string("unreadable_search_path")
                        detail["path"] = .string(path)
                        detail["message"] = .string(String(body[separator.upperBound...]))
                    } else {
                        detail["message"] = .string(diagnostic)
                    }
                } else {
                    detail["message"] = .string(diagnostic)
                }
            } else {
                detail["message"] = .string("Search diagnostic is not valid UTF-8; its text is unavailable.")
            }
            gap(detail)
        }
        return hasPathDiagnostic
    }

    /// Read Git rules once; grep supports unordered basename globs, not Git's ordered path language. Negations that may re-include a basename must prevent its
    /// exclusion.
    private static func enclosingRepository(_ path: URL) -> URL? {
        var directory = NativeAgentWorkspaceRoot.canonicalFileURL(path)
        while true {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    private static func grepIgnoreArguments(at root: URL) -> Result<[String], FileReadFailure> {
        let url = root.appendingPathComponent(".gitignore")
        let data: Data
        switch FileBytes().readbackData(at: url, maxBytes: 65_537, fromEnd: false) {
        case .absent: return .success([])
        case .unavailable(let error):
            return .failure(
                FileReadFailure(message: "Could not read repository ignore rules at \(url.path): \(error.localizedDescription)",
                code: "grep_ignore_unavailable"))
        case .present(let bytes): data = bytes
        }
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
            return .failure(
                FileReadFailure(message: "Repository .gitignore exceeds 65536 bytes or is not valid UTF-8; search exclusions are unavailable.",
                code: "grep_ignore_unavailable"))
        }
        let rules = text.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#") }
        var arguments: [String] = []
        for (index, rule) in rules.enumerated() {
            guard !rule.hasPrefix("!"), !rule.contains("\\"), !rule.hasSuffix(" ") else { continue }
            let directoryOnly = rule.hasSuffix("/")
            let pattern = directoryOnly ? String(rule.dropLast()) : rule
            guard !pattern.isEmpty, !pattern.contains("/"), !pattern.contains("**") else { continue }
            let mayReinclude = rules.dropFirst(index + 1).contains { later in
                guard later.hasPrefix("!") else { return false }
                let name = String(later.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if name.contains(where: { "*?[\\".contains($0) }) { return true }
                return fnmatch(pattern, (name as NSString).lastPathComponent, 0) == 0
            }
            guard !mayReinclude else { continue }
            arguments.append("--exclude-dir=\(pattern)")
            arguments.append("--exclude-dir=*/\(pattern)")
            if !directoryOnly {
                arguments.append("--exclude=\(pattern)")
                arguments.append("--exclude=*/\(pattern)")
            }
        }
        return .success(arguments)
    }

    /// Frame filename NUL line:text LF before decoding so LF inside a filename cannot split it. Only a known cap or deadline permits a partial final body; a
    /// cut filename stays a gap.
    static func grepMatchRecords(_ output: Data, capped: Bool) -> [(path: Data?, body: Data, partial: Bool, offset: Int)] {
        var remaining = output[...]
        var records: [(path: Data?, body: Data, partial: Bool, offset: Int)] = []
        while !remaining.isEmpty {
            let offset = remaining.startIndex
            guard let separator = remaining.firstIndex(of: 0) else {
                records.append((nil, Data(), false, offset))
                break
            }
            let path = Data(remaining[..<separator])
            let body = remaining[remaining.index(after: separator)...]
            guard let end = body.firstIndex(of: 10) else {
                records.append((path, capped ? Data(body) : Data(), capped, offset))
                break
            }
            var match = body[..<end]
            if match.last == 13 { match = match.dropLast() }
            records.append((path, Data(match), false, offset))
            remaining = body[body.index(after: end)...]
        }
        return records
    }

    /// Trim only a scalar cut by a known byte cap; other invalid bytes fail strict decoding.
    static func grepIncompleteUTF8SuffixCount(_ data: Data) -> Int {
        let tail = Array(data.suffix(4))
        guard !tail.isEmpty else { return 0 }
        var start = tail.count - 1
        while start > 0 && (0x80...0xBF).contains(tail[start]) { start -= 1 }
        let lead = tail[start]
        let width: Int
        switch lead {
        case 0xC2...0xDF: width = 2
        case 0xE0...0xEF: width = 3
        case 0xF0...0xF4: width = 4
        default: return 0
        }
        let count = tail.count - start
        guard count < width, tail[(start + 1)...].allSatisfy({ (0x80...0xBF).contains($0) }) else { return 0 }
        if count > 1 {
            let second = tail[start + 1]
            if (lead == 0xE0 && second < 0xA0) || (lead == 0xED && second > 0x9F)
                || (lead == 0xF0 && second < 0x90) || (lead == 0xF4 && second > 0x8F) { return 0 }
        }
        return count
    }
}
