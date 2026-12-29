import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `FileSystemActions+Grep.swift` | Descriptor-confined repository search and bounded match framing |

let connectorGrepMaxResults = 50

extension FileSystemActions {

    static func grep(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) async -> JSONValue {
        let pattern = input["pattern"]?.stringValue ?? ""
        if pattern.isEmpty { return errResult("pattern is required", code: "bad_input") }
        let rawMr = input["max_results"]
        guard let parsedMr = safeInt(rawMr, default: connectorGrepMaxResults), parsedMr >= 0 else {
            return errResult("max_results must be a nonnegative integer, got \(jsonRepr(rawMr))", code: "bad_input")
        }
        let reach = ctx.turn?.reach ?? .mind
        let maxResults = !reach.isCode ? min(parsedMr, connectorGrepMaxResults) : (rawMr ?? .null) == .null ? Int(Int32.max) : min(parsedMr, Int(Int32.max))
        let caseSensitive = input["case_sensitive"] != .bool(false)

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
        return await runVerifiedGrep(pattern: pattern, caseSensitive: caseSensitive, sliceCount: maxResults, searchPath: searchPath,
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
            cwdFD = parent.fd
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
                _ = Darwin.close(cwdFD)
                cwdFD = finalFD
                searchTarget = "."
                spawnDirectory = searchPath
            case mode_t(S_IFREG):
                searchFD = finalFD
                searchTarget = "/dev/fd/\(inheritedChildDescriptor)"
                fileDisplayPath = searchPath.path
            default:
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

    private static func runVerifiedGrep(pattern: String, caseSensitive: Bool, sliceCount: Int, searchPath: URL, searchTarget: String,
        spawnDirectory: URL?, fileDisplayPath: String?, cwdFD: Int32, searchFD: Int32, inheritedChildDescriptor: Int32,
        ctx: ConnectorActionContext) async -> JSONValue {
        let launch = "/usr/bin/grep"
        guard FileManager.default.isExecutableFile(atPath: launch) else {
            return errResult(
                "The macOS search tool /usr/bin/grep is unavailable. Repair the macOS installation before searching files.", code: "grep_unavailable")
        }
        var exclusions = [".git", ".build", "DerivedData*", "node_modules"].map { Exclusion(name: $0, directoryOnly: true) }
        var traversal: [String] = []
        if fileDisplayPath == nil {
            if let repository = enclosingRepository(searchPath) {
                switch grepExclusions(at: repository) {
                case .success(let rules): exclusions += rules
                case .failure(let failure): return errResult(failure.message, code: failure.code)
                }
            }
            traversal = ["-r", "-p"] + exclusions.flatMap(\.arguments)
            for ext in MacDocumentRead.documentKinds.keys {
                let suffix = ext.map { "[\($0.lowercased())\($0.uppercased())]" }.joined()
                traversal.append("--exclude=*.\(suffix)")
            }
        }
        if !caseSensitive { traversal.append("-i") }
        let args = traversal + [
            "-I", "-H", "-n", "-E", "--null", "--devices=skip",
            "-m", String(min(sliceCount + 1, Int(Int32.max))), "-e", pattern, "--", searchTarget,
        ]
        let environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

        let reach = ctx.turn?.reach ?? .mind, captureLimit = reach.isCode ? reach.room / 2 : 1_048_576
        let searchDeadline: TimeInterval = 30
        if fileDisplayPath != nil, MacDocumentRead.documentKinds[searchPath.pathExtension.lowercased()] != nil {
            return grepAnswer([], observed: 0, documents: DocumentScope(first: searchPath, count: 1), pattern: pattern, sliceCount: sliceCount,
                              searchPath: searchPath, captureLimit: captureLimit, searchDeadline: searchDeadline, ctx: ctx)
        }
        guard !Task.isCancelled else { return errResult(stoppedSearch.message, code: stoppedSearch.code) }
        let deadline = ProcessInfo.processInfo.systemUptime + searchDeadline
        let run = await runProcess(
            launch, args, cwdDescriptor: cwdFD,
            inheritDescriptor: searchFD >= 0
                ? (source: searchFD, target: inheritedChildDescriptor) : nil,
            deadline: deadline, environment: environment, captureByteLimit: captureLimit, captureAsBytes: true
        )
        return await grepReceipt(run, pattern: pattern, sliceCount: sliceCount, searchPath: searchPath, searchTarget: searchTarget,
            spawnDirectory: spawnDirectory, fileDisplayPath: fileDisplayPath, captureLimit: captureLimit, searchDeadline: searchDeadline, ctx: ctx) {
            await documentScope(searchPath, excluding: exclusions, cwd: cwdFD, environment: environment, deadline: deadline, ctx: ctx)
        }
    }

    private static func grepReceipt(_ run: FileSystemProcessRunResult, pattern: String, sliceCount: Int, searchPath: URL, searchTarget: String,
        spawnDirectory: URL?, fileDisplayPath: String?, captureLimit: Int, searchDeadline: TimeInterval, ctx: ConnectorActionContext,
        listDocuments: () async -> DocumentScope) async -> JSONValue {
        if !run.launched {
            if Task.isCancelled { return errResult(stoppedSearch.message, code: stoppedSearch.code) }
            if run.timedOut { return errResult(run.stderr, code: "grep_error") }
            return errResult("Could not start /usr/bin/grep: \(run.stderr)", code: "grep_error")
        }
        guard let raw = run.rawOutput else {
            return errResult("Search capture did not return its requested bytes; search coverage is unknown.", code: "grep_error")
        }
        let failure: String? = switch run.termination {
        case _ where run.timedOut: nil
        case .exited(0)?: nil
        case .exited(1)? where raw.stderr.isEmpty: nil
        case .exited(let status)?: "grep exited with status \(status). Search coverage is incomplete."
        case .signaled(let signal)?: "grep stopped on signal \(signal). Search coverage is incomplete."
        case nil: "grep's exit could not be verified. Search coverage is unknown."
        }
        let failed = failure != nil || run.captureReadFailed
        let documents: DocumentScope
        if fileDisplayPath != nil { documents = DocumentScope(files: 1) }
        else if !run.timedOut, !failed, !Task.isCancelled {
            documents = await listDocuments()
        } else { documents = DocumentScope(complete: false) }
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
        var lines: [String] = []
        var observed = 0
        var remaining = raw.stdout
        while !remaining.isEmpty {
            let offset = remaining.startIndex
            let separator = remaining.firstIndex(of: 0)
            let pathBytes = remaining[..<(separator ?? remaining.endIndex)]
            remaining = remaining.dropFirst(pathBytes.count + 1)
            let end = remaining.firstIndex(of: 10)
            let partial = end == nil && (run.stdoutTruncated || run.timedOut)
            var body = remaining[..<(end ?? remaining.endIndex)]
            remaining = remaining.dropFirst(body.count + 1)
            if end == nil && !partial { body = Data() }
            if end != nil && body.last == 13 { body = body.dropLast() }
            guard separator != nil, let recordPath = String(data: pathBytes, encoding: .utf8),
                  !recordPath.isEmpty else {
                gap(["code": .string("unreadable_match_path"),
                     "capture_byte_offset": .int(Int64(offset)),
                     "message": .string("Match filename is incomplete or not valid UTF-8; this record is unavailable.")])
                continue
            }
            guard let path = displayPath(recordPath) else { continue }
            var detail: [String: JSONValue] = ["path": .string(path), "capture_byte_offset": .int(Int64(offset))]
            guard let colon = body.firstIndex(of: 58), colon != body.startIndex,
                  body[..<colon].allSatisfy({ (48...57).contains($0) }) else {
                detail["code"] = .string("unreadable_match_record")
                detail["message"] = .string("The match's line number is unavailable; this record is omitted.")
                gap(detail)
                continue
            }
            let line = String(decoding: body[..<colon], as: UTF8.self)
            detail["line"] = .string(line)
            let text = body[body.index(after: colon)...]
            let kept = partial ? MacFileText.completeUTF8End(text) : text.count
            guard let decoded = String(data: text.prefix(kept), encoding: .utf8) else {
                detail["code"] = .string("invalid_utf8")
                detail["message"] = .string("This matched line is not valid UTF-8; its text is unavailable.")
                gap(detail)
                continue
            }
            if partial {
                detail["code"] = .string("capture_cut_line")
                detail["dropped_trailing_utf8_bytes"] = .int(Int64(text.count - kept))
                detail["message"] = .string("Capture ended inside this line; output retains only its captured text through the last complete character.")
                gap(detail)
            }
            observed += 1
            if lines.count < sliceCount { lines.append(path + ":" + line + ":" + decoded) }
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
        if run.timedOut || documents.timedOut {
            gap(["code": .string("search_timed_out"),
                 "deadline_seconds": .int(Int64(searchDeadline)),
                 "message": .string("""
                     Search reached its \(Int(searchDeadline))-second deadline; these are only the matches captured before it stopped. Narrow the \
                     path or pattern; no matches does not establish absence.
                     """)])
        }
        if let failure {
            if raw.stdout.isEmpty && !hasPathDiagnostic {
                let diagnostic = String(data: raw.stderr, encoding: .utf8)
                    ?? "Search diagnostic is not valid UTF-8; its text is unavailable."
                return errResult(failure + "\n" + diagnostic, code: "grep_error")
            }
            var detail: [String: JSONValue] = ["code": .string("search_incomplete"), "message": .string(failure)]
            if case .exited(let status)? = run.termination { detail["exit_status"] = .int(Int64(status)) }
            if case .signaled(let signal)? = run.termination { detail["termination_signal"] = .int(Int64(signal)) }
            gap(detail)
        }
        return grepAnswer(lines, observed: observed, documents: documents, pattern: pattern, sliceCount: sliceCount,
                          searchPath: searchPath, captureLimit: captureLimit, searchDeadline: searchDeadline, ctx: ctx,
                          gaps: gaps, gapCount: gapCount, timedOut: run.timedOut || documents.timedOut, failed: failed, cut: run.stdoutTruncated)
    }

    private static func grepAnswer(_ lines: [String], observed: Int, documents: DocumentScope, pattern: String, sliceCount: Int,
                                   searchPath: URL, captureLimit: Int, searchDeadline: TimeInterval, ctx: ConnectorActionContext,
                                   gaps: [JSONValue] = [], gapCount: Int = 0, timedOut: Bool = false, failed: Bool = false, cut: Bool = false) -> JSONValue {
        var next: JSONValue?
        var missing: [JSONValue] = []
        if !documents.complete { missing.append(.object(["code": .string("document_listing_incomplete")])) }
        if let first = documents.first {
            missing.append(.object(["code": .string("documents_unsearched"), "count": .int(Int64(documents.count))]))
            var args: [String: JSONValue] = ["query": .string(pattern)]
            if first != searchPath {
                args["path"] = .string(first.deletingLastPathComponent().path)
                args["match"] = .string(first.lastPathComponent.hasPrefix(".") ? ".*" : "*")
            } else { args["path"] = .string(searchPath.path) }
            if pattern.contains(where: { !$0.isWhitespace }) {
                next = .object(["tool": .string("app"), "input": .object(["action": .string("files.read"), "args": .object(args)])])
            }
        }
        let gapCount = gapCount + missing.count
        let gaps = Array((missing + gaps).prefix(connectorGrepMaxResults))
        let selectedText = lines.joined(separator: "\n")
        let characters = ctx.turn?.reach.isCode == true ? captureLimit : connectorResultMaxChars
        let outputClipped = selectedText.count > characters
        let output = outputClipped
            ? String(selectedText.prefix(characters)) + "\n[match output truncated]"
            : selectedText
        let limitReached = observed > sliceCount || observed == Int(Int32.max)
        let omittedObserved = observed - lines.count
        let whole = !limitReached && !outputClipped && !cut && gapCount == 0
        return told(GrepMatches(output: output, matches: lines.count, path: searchPath.path, pattern: pattern,
            coverage: .init(complete: whole, filesInScope: documents.complete ? documents.files : nil,
                scope: "POSIX ERE on text bytes. Skips binaries, devices, recursive symlinks, .git, .build, DerivedData*, node_modules "
                    + "and root ignore basename globs. Explicit files bypass ignores.",
                matchesAreTotal: whole, observedMatchesLowerBound: observed, omittedObservedMatches: omittedObserved,
                matchLimitReached: limitReached, outputTruncated: outputClipped, outputCharacterLimit: characters,
                captureTruncated: cut, captureByteLimit: captureLimit, gapCount: gapCount, gapsOmitted: gapCount - gaps.count),
            gaps: gaps,
            coverageNote: whole ? nil : next == nil ? "Partial line count. See gaps and limits."
                : "Partial. next_call searches one file or folder by words, without recursion or regex.",
            timedOut: timedOut, deadlineSeconds: Int(searchDeadline), nextCall: next),
            status: timedOut || failed || !missing.isEmpty ? "partial" : "completed")
    }

    private struct Exclusion {
        let name: String
        let directoryOnly: Bool

        var arguments: [String] {
            (directoryOnly ? ["--exclude-dir"] : ["--exclude-dir", "--exclude"]).flatMap {
                ["\($0)=\(name)", "\($0)=*/\(name)"]
            }
        }
    }

    private struct DocumentScope {
        var first: URL?
        var count = 0
        var files = 0
        var complete = true
        var timedOut = false
    }

    private static func documentScope(_ path: URL, excluding rules: [Exclusion], cwd: Int32,
                                      environment: [String: String], deadline: TimeInterval, ctx: ConnectorActionContext) async -> DocumentScope {
        let kinds = MacDocumentRead.documentKinds
        var args = ["-P", "."]
        for rule in rules {
            args += ["!", "-path", "."]
            if rule.directoryOnly { args += ["-type", "d"] }
            args += ["-name", rule.name, "-prune", "-o"]
        }
        args += ["-type", "f", "-print0"]
        guard !Task.isCancelled else { return DocumentScope(complete: false) }
        let listing = await runProcess("/usr/bin/find", args, cwdDescriptor: cwd, deadline: deadline, environment: environment,
                                 captureByteLimit: 33_554_432, captureAsBytes: true)
        guard let raw = listing.rawOutput else { return DocumentScope(complete: false, timedOut: listing.timedOut) }
        var scope = DocumentScope(complete: listing.launched && listing.status == 0 && !listing.timedOut && !listing.stdoutTruncated
            && !listing.captureReadFailed && raw.stderr.isEmpty && !listing.stderrTruncated, timedOut: listing.timedOut)
        var bytes = raw.stdout[...]
        while let end = bytes.firstIndex(of: 0) {
            defer { bytes = bytes[bytes.index(after: end)...] }
            guard let name = String(data: bytes[..<end], encoding: .utf8), name.hasPrefix("./") else { scope.complete = false; continue }
            guard kinds[(name as NSString).pathExtension.lowercased()] != nil else { scope.files += 1; continue }
            let file = path.appendingPathComponent(String(name.dropFirst(2)), isDirectory: false)
            guard !isSensitiveDataPath(file, ctx) else { continue }
            scope.count += 1
            if scope.first == nil || file.deletingLastPathComponent().path == path.path { scope.first = file }
        }
        if !bytes.isEmpty { scope.complete = false }
        return scope
    }

    private static func recordGrepDiagnostics(_ stderr: Data, stderrTruncated: Bool, searchTarget: String,
        displayPath: (String) -> String?, gap: ([String: JSONValue]) -> Void) -> Bool {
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

    private static func enclosingRepository(_ path: URL) -> URL? {
        var directory = NativeAgentWorkspaceRoot.canonicalFileURL(path)
        while true {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    private static func grepExclusions(at root: URL) -> Result<[Exclusion], FileReadFailure> {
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
        var arguments: [Exclusion] = []
        for (index, rule) in rules.enumerated() {
            guard !rule.hasPrefix("!"), !rule.contains("\\"), !rule.hasSuffix(" ") else { continue }
            let directoryOnly = rule.hasSuffix("/")
            let pattern = directoryOnly ? String(rule.dropLast()) : rule
            guard !pattern.isEmpty, !pattern.contains("/"), !pattern.contains("**") else { continue }
            let mayReinclude = rules.dropFirst(index + 1).contains { later in
                guard later.hasPrefix("!") else { return false }
                let name = String(later.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if name.contains(where: { "*?[\\".contains($0) }) { return true }
                return unsafe fnmatch(pattern, (name as NSString).lastPathComponent, 0) == 0
            }
            guard !mayReinclude else { continue }
            arguments.append(Exclusion(name: pattern, directoryOnly: directoryOnly))
        }
        return .success(arguments)
    }
}
