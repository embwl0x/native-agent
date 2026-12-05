import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `FileSystemActions+GitReads.swift` | Read-only Git commands, sandbox policy and checked receipts |

extension FileSystemActions {
    package static func gitStatus(
        _ input: [String: JSONValue], _ ctx: ConnectorActionContext, timeout: TimeInterval = 15, captureByteLimit: Int? = nil) -> JSONValue {
        guard let cwd = gitResolveCwd(input, ctx) else {
            return gitCwdBlocked(input, ctx, tool: "git_status")
        }
        let run = runGit(["status", "--short", "--branch"], cwd: cwd, timeout: timeout, label: "git status", context: ctx, captureByteLimit: captureByteLimit)
        if case .failure(let f) = run { return f }
        guard case .success(let result) = run else { return errResult("git status failed", code: "git_unavailable") }

        var fields = gitStatusFields(result.stdout)
        fields["cwd"] = .string(cwd.path)
        return .object(fields)
    }

    private static func gitStatusFields(_ output: String) -> [String: JSONValue] {
        var staged: [JSONValue] = []
        var unstaged: [JSONValue] = []
        var untracked: [JSONValue] = []
        var branch = ""
        var upstream: String?
        var ahead = 0
        var behind = 0
        for (idx, line) in splitLines(output).enumerated() {
            if idx == 0 && line.hasPrefix("## ") {
                let header = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if header.contains("[ahead ") {
                    ahead = parseTrailingInt(header, after: "[ahead ") ?? 0
                }
                if header.contains("behind ") {
                    behind = parseTrailingInt(header, after: "behind ") ?? 0
                }
                let tracking = header.components(separatedBy: "...")
                branch = tracking[0].components(separatedBy: " [")[0]
                if tracking.count > 1 { upstream = tracking[1].components(separatedBy: " [")[0] }
                continue
            }
            let chars = Array(line)
            if chars.count < 2 { continue }
            let x = chars[0]
            let y = chars[1]
            let fname = chars.count > 3 ? String(chars[3...]) : ""
            if x == "?" && y == "?" {
                untracked.append(.string(fname))
            } else {
                if x != " " && x != "?" { staged.append(.string(fname)) }
                if y != " " && y != "?" { unstaged.append(.string(fname)) }
            }
        }
        let clean = staged.isEmpty && unstaged.isEmpty && untracked.isEmpty
        return [
            "ok": .bool(true),
            "branch": .string(branch),
            "upstream": upstream.map(JSONValue.string) ?? .null,
            "status": .string("ok"),
            "ahead": .int(Int64(ahead)),
            "behind": .int(Int64(behind)),
            "clean": .bool(clean),
            "staged": .array(staged),
            "unstaged": .array(unstaged),
            "untracked": .array(untracked),
        ]
    }


    static func gitDiff(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        guard let cwd = gitResolveCwd(input, ctx) else {
            return gitCwdBlocked(input, ctx, tool: "git_diff")
        }
        let staged: Bool = {
            if case .bool(let b)? = input["staged"] { return b }
            return false
        }()
        let pathFilter = input["path"]?.stringValue ?? ""
        let since = gitSince(input)
        if !since.isEmpty && staged { return errResult("since reads committed changes; omit staged", code: "bad_input") }
        var args = since.isEmpty ? ["diff"] : ["log", "--since-as-filter=\(since)", "--format=commit %h %s", "--patch"]
        args += ["--no-ext-diff", "--no-textconv"]
        if staged { args.append("--staged") }
        if !pathFilter.isEmpty { args.append(contentsOf: ["--", pathFilter]) }

        let run = runGit(args, cwd: cwd, timeout: 30, label: "git diff", context: ctx, okStatuses: [0, 1],
            captureByteLimit: 16 * 1024 * 1024)
        if case .failure(let f) = run { return f }
        guard case .success(let result) = run else { return errResult("git diff failed", code: "git_unavailable") }
        return .object([
            "ok": .bool(true),
            "staged": .bool(staged),
            "since": since.isEmpty ? .null : .string(since),
            "status": .string("ok"),
            "diff": .string(result.stdout),
            "cwd": .string(cwd.path),
            "bytes": .int(Int64(result.stdout.unicodeScalars.count)),
        ])
    }

    static func gitLog(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        guard let cwd = gitResolveCwd(input, ctx) else {
            return gitCwdBlocked(input, ctx, tool: "git_log")
        }
        let parsed = safeInt(input["limit"], default: 10)
        let limit = max(1, min((parsed == nil || parsed == 0) ? 10 : parsed!, 100))
        let since = gitSince(input)
        var args = ["log", "--format=%x1e%h|%an|%ai|%s", "--name-only"]
        args.append(since.isEmpty ? "-n\(limit + 1)" : "--since-as-filter=\(since)")
        let pathFilter = input["path"]?.stringValue ?? ""
        if !pathFilter.isEmpty { args += ["--", pathFilter] }

        let run = runGit(args, cwd: cwd, timeout: 15, label: "git log", context: ctx, captureByteLimit: 16 * 1024 * 1024)
        if case .failure(let f) = run { return f }
        guard case .success(let result) = run else { return errResult("git log failed", code: "git_unavailable") }

        var commits: [JSONValue] = []
        var files: Set<String> = []
        let records = result.stdout.components(separatedBy: "\u{1e}").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for record in records.prefix(since.isEmpty ? limit : records.count) {
            let lines = splitLines(record)
            guard let line = lines.first else { continue }
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            let changed = lines.dropFirst().filter { !$0.isEmpty }
            files.formUnion(changed)
            if commits.count >= limit { continue }
            commits.append(.object([
                "hash": .string(parts.count > 0 ? parts[0] : ""),
                "author": .string(parts.count > 1 ? parts[1] : ""),
                "date": .string(parts.count > 2 ? parts[2] : ""),
                "subject": .string(parts.count > 3 ? parts[3] : ""),
                "files": .array(changed.map(JSONValue.string)),
            ]))
        }
        return .object([
            "ok": .bool(true),
            "commits": .array(commits),
            "cwd": .string(cwd.path),
            "status": .string("ok"),
            "count": .int(Int64(commits.count)),
            "since": since.isEmpty ? .null : .string(since),
            "files": .array(files.sorted().map(JSONValue.string)),
            "has_more": .bool(records.count > limit),
            "history_state": .string(result.historyState ?? "committed"),
            "coverage": .string(since.isEmpty
                ? "Files across returned commits only; has_more means older commit details and files were omitted. Git quotes unusual filenames."
                : """
                    Files across every matching commit in the period; has_more means older commit details were omitted, not their files. Git \
                    quotes unusual filenames.
                    """),
        ])
    }

    static func gitSince(_ input: [String: JSONValue]) -> String {
        let since = (input["since"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return NativeTimestampFormat.dateWordWindow(since).map { NativeTimestampFormat.plainZulu($0.start) } ?? since
    }


    static func repoDirtySummary(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        guard let cwd = gitResolveCwd(input, ctx) else {
            return gitCwdBlocked(input, ctx, tool: "repo_dirty_summary")
        }
        let parsed = safeInt(input["log_limit"], default: 5)
        let logLimit = min((parsed == nil || parsed == 0) ? 5 : parsed!, 20)

        let statusRun = runGit(["status", "--short", "--branch"], cwd: cwd, timeout: 15,
                               label: "git status", context: ctx)
        switch statusRun {
        case .failure(let f): return f
        case .success(let status):
            let logRun = runGit(["log", "-n\(logLimit)", "--format=%h|%s"], cwd: cwd, timeout: 15,
                                label: "git log", context: ctx)
            if case .failure(let lf) = logRun { return lf }

            var commits: [JSONValue] = []
            if case .success(let log) = logRun {
                for line in splitLines(log.stdout) {
                    let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    commits.append(.object([
                        "hash": .string(parts.count > 0 ? parts[0] : ""),
                        "subject": .string(parts.count > 1 ? parts[1] : ""),
                    ]))
                }
            }
            var fields = gitStatusFields(status.stdout)
            fields["commits"] = .array(commits)
            if case .success(let log) = logRun { fields["history_state"] = .string(log.historyState ?? "committed") }
            fields["cwd"] = .string(cwd.path)
            return .object(fields)
        }
    }


    package enum GitRun: Sendable {
        case success(GitResult)
        case failure(JSONValue)
    }
    package struct GitResult: Sendable {
        package let stdout: String
        let status: Int32
        var historyState: String? = nil
    }

    static func gitResolveCwd(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> URL? {
        let rawCwd = input["cwd"]?.stringValue ?? ""
        let base = rawCwd.isEmpty ? "." : rawCwd
        let cwd = resolvePath(base, repoRoot: ctx.repoRoot)
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(cwd, allowed) { return nil }
        return cwd
    }

    static func gitCwdBlocked(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, tool: String) -> JSONValue {
        let rawCwd = input["cwd"]?.stringValue ?? ""
        let base = rawCwd.isEmpty ? "." : rawCwd
        let cwd = resolvePath(base, repoRoot: ctx.repoRoot)
        let allowed = allowedRoots(ctx)
        return errResult(
            "\(tool) cwd '\(cwd.path)' is outside allowed sandbox roots: \(rootsRepr(allowed))",
            code: "path_not_allowed"
        )
    }

    /// Keep incomplete output and process failures unavailable; unsuccessful exits retain stderr. GIT_OPTIONAL_LOCKS=0 prevents index stat-cache writes during
    /// concurrent reads.
    static let gitReadOnlyEnvironmentOverrides: [String: String] = [
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_TERMINAL_PROMPT": "0",
        "PATH": gitSanitizedSearchPath,
    ]

    static let gitSanitizedSearchPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    static func gitExecutablePath() -> String? {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/git") ? "/usr/bin/git" : nil
    }

    /// Override repository-controlled execution: diff/textconv drivers, fsmonitor, hooks and pager cannot run on reads.
    static let gitReadOnlyConfigOverrideArgs: [String] = [
        "--no-pager",
        "-c", "core.fsmonitor=false",
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.pager=cat",
        "-c", "core.sshCommand=",
        "-c", "diff.external=",
        "-c", "protocol.ext.allow=never",
    ]

    static var gitReadOnlyEnvironment: [String: String] {
        ManagedProcess.agentEnvironment()
            .merging(gitReadOnlyEnvironmentOverrides) { _, override in override }
    }

    /// Confine children at execution so conversion, submodules or concurrent config changes cannot expand read authority.
    static func gitReadOnlySandboxProfile(_ ctx: ConnectorActionContext, denyingReadRoots: [URL] = []) -> String {
        func quoted(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        // Explicit Seatbelt alternatives must match the file fence's case-folded sensitive paths.
        func foldedPattern(_ path: String) -> String {
            path.map { character in
                let value = String(character)
                let forms = Set([value, value.lowercased(), value.uppercased()]).sorted()
                    .map { NSRegularExpression.escapedPattern(for: $0) }
                return forms.count == 1 ? forms[0] : "(" + forms.joined(separator: "|") + ")"
            }.joined()
        }
        var rules = [
            "(version 1)", "(allow default)",
            "(deny file-write*)", "(allow file-write* (literal \"/dev/null\"))",
            "(deny network*)", "(deny appleevent-send)", "(deny mach-lookup)",
            // Seatbelt accepts signal; process-signal is not an operation.
            "(deny signal)",
        ]
        let roots = allowedRoots(ctx)
        if !roots.isEmpty {
            let runtimeRoots = ["/System/Library", "/usr/lib", "/usr/libexec", "/usr/bin", "/bin", "/sbin", "/Library/Developer",
                "/Applications/Xcode.app/Contents/Developer"]
            let reads = (runtimeRoots + roots.map(\.path))
                .map { "(subpath \(quoted($0)))" }.joined(separator: " ")
            let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
            rules += [
                "(deny file-read-data)",
                """
                    (allow file-read-data \(reads) (literal \"/dev/null\") (literal \"/dev/random\") (literal \"/dev/urandom\") (literal \
                    \(quoted(home + "/.gitconfig"))) (literal \(quoted(home + "/.config/git/config"))))
                    """,
            ]
        }
        let dataRoot = NativeAgentWorkspaceRoot.canonicalFileURL(ctx.dataRoot ?? PersistenceCore.defaultDataRoot())
        // A local backup's payload is fenced as the data root it copies.
        let dataPattern = foldedPattern(dataRoot.path) + "(/" + foldedPattern("backups") + "/[^/]+/" + foldedPattern("data") + ")?"
        let fencedSegments = [
            MacControlSensitivePathFence.jevCredential, MacControlSensitivePathFence.peerAccounts, MacControlSensitivePathFence.peerClaims,
            MacControlSensitivePathFence.approvals, MacControlSensitivePathFence.memoryVault, MacControlSensitivePathFence.remoteIdentities,
        ]
        let fencedPaths = fencedSegments.map { $0.joined(separator: "/") } + [MacControlSensitivePathFence.mcpServerConfig]
        for path in connectorSensitiveDataSubpaths.sorted() + fencedPaths {
            rules.append("(deny file-read-data (regex \(quoted("^" + dataPattern + "/" + foldedPattern(path) + "(/|$)"))))")
        }
        for suffix in [
            "/[^/]+" + foldedPattern(".bin") + "$",
            "/" + foldedPattern("connectors") + "/(.*/)?("
                + ["auth.json", "credential.json", "credentials.json"].map(foldedPattern).joined(separator: "|") + ")(/|$)",
            "/" + foldedPattern("tools/.manifest_signing_key") + "[^/]*(/|$)",
            "/" + foldedPattern("catalog/.pack_signing_key") + "[^/]*(/|$)",
        ] {
            rules.append("(deny file-read-data (regex \(quoted("^" + dataPattern + suffix))))")
        }
        for root in denyingReadRoots {
            let path = NativeAgentWorkspaceRoot.canonicalFileURL(root).path
            rules.append("(deny file-read-data (regex \(quoted("^" + foldedPattern(path) + "(/|$)"))))")
        }
        return rules.joined(separator: "\n")
    }

    package static func runGit(
        _ args: [String],
        cwd: URL,
        timeout: TimeInterval,
        label: String,
        context: ConnectorActionContext,
        okStatuses: [Int32] = [0],
        captureByteLimit: Int? = nil
    ) -> GitRun {
        guard let git = gitExecutablePath() else {
            return .failure(errResult("""
                /usr/bin/git is unavailable. Install or repair Apple's Command Line Tools (xcode-select --install), then request this read \
                again.
                """, code: "git_unavailable"))
        }
        let directoryFD: Int32
        do { directoryFD = try VerifiedPath.open(cwd, flags: O_RDONLY | O_DIRECTORY) }
        catch {
            return .failure(errResult("The authorized Git directory could not be verified.", code: "path_not_allowed"))
        }
        defer { _ = Darwin.close(directoryFD) }
        let sandbox = "/usr/bin/sandbox-exec"
        guard FileManager.default.isExecutableFile(atPath: sandbox) else {
            return .failure(errResult("Git read-only protection is unavailable.", code: "git_unavailable"))
        }
        func execute(_ arguments: [String], label: String, accepted: [Int32]) -> GitRun {
            let run = runProcess(sandbox, ["-p", gitReadOnlySandboxProfile(context), git] + gitReadOnlyConfigOverrideArgs + arguments,
                                 cwdDescriptor: directoryFD, timeout: timeout,
                                 environment: gitReadOnlyEnvironment, captureByteLimit: captureByteLimit)
            if run.timedOut { return .failure(errResult("\(label) timed out", code: "git_unavailable")) }
            if !run.launched {
                return .failure(errResult("Git could not be started with read-only access: \(run.stderr)", code: "git_unavailable"))
            }
            if run.stdoutTruncated || run.stderrTruncated || run.captureReadFailed {
                return .failure(errResult("\(label) output is incomplete: \(run.stderr)", code: "git_unavailable"))
            }
            if !accepted.contains(run.status) {
                let err = (run.stderr.isEmpty ? run.stdout : run.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                if err.localizedCaseInsensitiveContains("not a git repository") {
                    return .failure(errResult("This folder is not in a Git repository, so there is no branch, change or commit to read.",
                        code: "not_a_repository"))
                }
                return .failure(errResult(err.isEmpty ? "\(label) exited \(run.status)" : err, code: "git_unavailable"))
            }
            return .success(GitResult(stdout: run.stdout, status: run.status))
        }
        if args.first == "log" {
            // Only an explicit porcelain-v2 unborn header proves no history; failed logs and broken refs cannot.
            let head = execute(["status", "--porcelain=v2", "--branch", "--untracked-files=no"],
                label: "git history state", accepted: [0])
            switch head {
            case .failure(let failure): return .failure(failure)
            case .success(let result):
                let headers = result.stdout.split(separator: "\n").filter { $0.hasPrefix("# branch.oid ") }
                guard headers.count == 1 else {
                    return .failure(
                        errResult("Git did not report its history state; repair the repository's HEAD before reading history.", code: "git_unavailable"))
                }
                if headers[0] == "# branch.oid (initial)" {
                    return .success(GitResult(stdout: "", status: 0, historyState: "unborn"))
                }
            }
        }
        return execute(args, label: label, accepted: okStatuses)
    }

}

private func splitLines(_ text: String) -> [String] {
    if text.isEmpty { return [] }
    var lines: [String] = []
    var current = ""
    var previousWasCR = false
    // Scalar boundaries recognize CRLF and every universal line separator.
    for scalar in text.unicodeScalars {
        if previousWasCR && scalar.value == 0x0A {
            previousWasCR = false
            continue
        }
        previousWasCR = scalar.value == 0x0D
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029:
            lines.append(current)
            current = ""
        default:
            current.unicodeScalars.append(scalar)
        }
    }
    if !current.isEmpty { lines.append(current) }
    return lines
}

func parseTrailingInt(_ s: String, after marker: String) -> Int? {
    guard let r = s.range(of: marker) else { return nil }
    let rest = s[r.upperBound...]
    var digits = ""
    for ch in rest {
        if ch == "]" || ch == "," { break }
        digits.append(ch)
    }
    return Int(digits.trimmingCharacters(in: .whitespaces))
}
