import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActions+Builder.swift` | File, Git, shell, SwiftPM, install, restart and remote nodes |

private struct MacFileExcerptArgs: MacWireArgs {
    static let pathField = DoorFieldDescriptor.string("path", "Absolute path or path relative to the NativeAgent repo root.", required: true)
    static let queryField = DoorFieldDescriptor.string("query", """
        Every whitespace-separated term must occur on a line, case-insensitively; empty reads consecutive lines. Search \
        pages fit 24000 serialized bytes; a larger single record is refused, never split.
        """)
    static let versionField = DoorFieldDescriptor.string("version", """
        Copy next unchanged for continuation. file_changed means restart at start_line 1 without version.
        """)
    static let positionField = DoorFieldDescriptor.string("position", """
        A position a previous reading returned; next carries it. Alone, reads only lines completed after it and returns the next \
        position; a replaced, shrunk or rewritten file reports lineage broken and reads from its beginning.
        """)
    static let startLineField = DoorFieldDescriptor.int("start_line", "1-based start line, default 1.")
    static let maxLinesField = DoorFieldDescriptor.int("max_lines", """
        Maximum lines, default 80, capped at 240. Requested text is capped at 1 MiB; for a larger window narrow this value, \
        or use files.read byte windows for very long lines.
        """)
    static let doorFields: [DoorFieldDescriptor] = [pathField, queryField, versionField, positionField, startLineField, maxLinesField]

    let path: String
    let query: String?
    let version: String?
    let position: String?
    let startLine: DoorNumberLiteral?
    let maxLines: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredString(Self.pathField)
        query = try door.string(Self.queryField)
        version = try door.string(Self.versionField)
        position = try door.string(Self.positionField)
        startLine = try door.numberLiteral(Self.startLineField)
        maxLines = try door.numberLiteral(Self.maxLinesField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = JSONValue.string(path)
        fields[Self.queryField.name] = query.map(JSONValue.string)
        fields[Self.versionField.name] = version.map(JSONValue.string)
        fields[Self.positionField.name] = position.map(JSONValue.string)
        fields[Self.startLineField.name] = startLine?.wire
        fields[Self.maxLinesField.name] = maxLines?.wire
        return fields
    }
}

private struct MacGrepArgs: MacWireArgs {
    static let patternField = DoorFieldDescriptor.string("pattern", """
        POSIX extended regular expression, matched byte-wise by macOS grep (C locale). Recursive searches skip .git, \
        .build, DerivedData*, node_modules and supported repository-root .gitignore basename globs; path-specific and \
        nested rules are not applied. Other hidden text files remain searchable. Binary files and recursive symlinks are \
        skipped. Unreadable children and undecodable matched lines appear as named gaps; readable siblings remain. A \
        30-second deadline returns partial coverage, even with no matches.
        """, required: true)
    static let pathField = DoorFieldDescriptor.string("path", """
        Directory or file to search. Defaults to a verified NativeAgent source checkout when present, otherwise the \
        canonical NativeAgent workspace.
        """)
    static let maxResultsField = DoorFieldDescriptor.int("max_results", """
        Maximum selected result lines, default/cap 50. Inspect coverage: a reached limit is not a total count. Narrow \
        path/pattern to recover omitted matches; output is bounded to 30000 characters and engine capture to 1 MiB.
        """)
    static let doorFields: [DoorFieldDescriptor] = [patternField, pathField, maxResultsField]

    let pattern: String
    let path: String?
    let maxResults: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        pattern = try door.requiredString(Self.patternField)
        path = try door.string(Self.pathField)
        maxResults = try door.numberLiteral(Self.maxResultsField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.patternField.name] = JSONValue.string(pattern)
        fields[Self.pathField.name] = path.map(JSONValue.string)
        fields[Self.maxResultsField.name] = maxResults?.wire
        return fields
    }
}

private struct MacGitStatusArgs: MacWireArgs {
    static let cwdField = DoorFieldDescriptor.string("cwd", """
        Repository directory. Defaults to a verified NativeAgent source checkout when present, otherwise the canonical \
        NativeAgent workspace.
        """)
    static let doorFields: [DoorFieldDescriptor] = [cwdField]

    let cwd: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cwd = try door.string(Self.cwdField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.cwdField.name] = cwd.map(JSONValue.string)
        return fields
    }
}

private struct MacGitDiffArgs: MacWireArgs {
    static let stagedField = DoorFieldDescriptor.bool("staged", "Use --staged.")
    static let sinceField = DoorFieldDescriptor.string("since", """
        Optional committed history boundary: today means local midnight; otherwise a Git date. Cannot combine with staged.
        """)
    static let pathField = DoorFieldDescriptor.string("path", "Optional path filter.")
    static let doorFields: [DoorFieldDescriptor] = [MacGitStatusArgs.cwdField, stagedField, sinceField, pathField]

    let cwd: String?
    let staged: Bool?
    let since: String?
    let path: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cwd = try door.string(MacGitStatusArgs.cwdField)
        staged = try door.bool(Self.stagedField)
        since = try door.string(Self.sinceField)
        path = try door.string(Self.pathField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[MacGitStatusArgs.cwdField.name] = cwd.map(JSONValue.string)
        fields[Self.stagedField.name] = staged.map(JSONValue.bool)
        fields[Self.sinceField.name] = since.map(JSONValue.string)
        fields[Self.pathField.name] = path.map(JSONValue.string)
        return fields
    }
}

private struct MacGitLogArgs: MacWireArgs {
    static let limitField = DoorFieldDescriptor.int("limit", "Commit count, default 10, capped at 100.")
    static let sinceField = DoorFieldDescriptor.string("since", "Optional history boundary: today means local midnight; otherwise a Git date.")
    static let doorFields: [DoorFieldDescriptor] = [MacGitStatusArgs.cwdField, limitField, sinceField, MacGitDiffArgs.pathField]

    let cwd: String?
    let limit: DoorNumberLiteral?
    let since: String?
    let path: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cwd = try door.string(MacGitStatusArgs.cwdField)
        limit = try door.numberLiteral(Self.limitField)
        since = try door.string(Self.sinceField)
        path = try door.string(MacGitDiffArgs.pathField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[MacGitStatusArgs.cwdField.name] = cwd.map(JSONValue.string)
        fields[Self.limitField.name] = limit?.wire
        fields[Self.sinceField.name] = since.map(JSONValue.string)
        fields[MacGitDiffArgs.pathField.name] = path.map(JSONValue.string)
        return fields
    }
}

private struct MacRepoDirtySummaryArgs: MacWireArgs {
    static let logLimitField = DoorFieldDescriptor.int("log_limit", "Recent commit count, default 5, capped at 20.")
    static let doorFields: [DoorFieldDescriptor] = [MacGitStatusArgs.cwdField, logLimitField]

    let cwd: String?
    let logLimit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cwd = try door.string(MacGitStatusArgs.cwdField)
        logLimit = try door.numberLiteral(Self.logLimitField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[MacGitStatusArgs.cwdField.name] = cwd.map(JSONValue.string)
        fields[Self.logLimitField.name] = logLimit?.wire
        return fields
    }
}

struct MacApplyPatchArgs: DoorArgs {
    static let patchField = DoorFieldDescriptor.string("patch", "Required. The unified diff text. Will be written to a tmpfile before git apply.", required: true)
    static let cwdField = DoorFieldDescriptor.string("cwd", """
        Optional existing working directory. Relative paths resolve in the canonical NativeAgent workspace/source checkout. \
        Active Full Mac may select an ordinary absolute external project; sensitive authority and protected system paths \
        remain denied.
        """)
    static let threeWayField = DoorFieldDescriptor("three_way", ToolSchema.nullable(ToolSchema.boolSchema("""
        Optional. Default true; passes --3way only inside a Git repository. Outside a repository, uses plain apply. Set \
        false for strict apply that fails fast on context mismatch.
        """)), required: false)
    static let doorFields: [DoorFieldDescriptor] = [patchField, cwdField, threeWayField]

    let patch: String
    let cwd: String?
    let threeWay: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        patch = try door.requiredString(Self.patchField)
        cwd = try door.string(Self.cwdField)
        threeWay = try door.bool(Self.threeWayField)
    }
}

struct MacInstallAppArgs: DoorArgs {
    static let reasonField = DoorFieldDescriptor.string("reason", "Required. Why the install/rebuild is needed; lands in the audit envelope.", required: true)
    static let startDelaySecondsField = DoorFieldDescriptor.number("start_delay_seconds", """
        Optional. Delay before launching install_app.sh so the final chat reply can persist. Defaults to app.restart's \
        grace window and is clamped to 5...120 seconds.
        """)
    static let doorFields: [DoorFieldDescriptor] = [reasonField, startDelaySecondsField]

    let reason: String
    let startDelaySeconds: Double?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        reason = try door.requiredString(Self.reasonField)
        startDelaySeconds = try door.number(Self.startDelaySecondsField).map { max(5, min(120, $0)) }
    }
}

private struct MacRestartAppArgs: DoorArgs {
    static let reasonField = DoorFieldDescriptor.string("reason", """
        Required. Why the restart is needed (lands in the audit envelope at data/restart_audit/<uuid>.json).
        """, required: true)
    static let doorFields: [DoorFieldDescriptor] = [reasonField]

    let reason: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        reason = try door.requiredString(Self.reasonField)
    }
}

extension MacActions {
    static func builderActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacFileExcerptArgs.self,
                name: "file_excerpt",
                availability: .files, run: MacFileExcerptArgs.local,
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read numbered lines of a local text file, or query its whole source for matching complete lines with positions and \
                    coverage. Continue with next unchanged. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacGrepArgs.self,
                name: "grep",
                availability: .files, run: MacGrepArgs.local,
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Search inside local text files for lines matching a pattern or phrase. Returns bounded matching text with file paths, line \
                    numbers and explicit coverage; narrow the path/pattern when results are limited. Available only when Full Mac file access \
                    is active.
                    """
            ),
            ActionDescriptor(MacGitStatusArgs.self,
                name: "git_status",
                availability: .files, run: MacGitStatusArgs.local,
                toolClass: .read,
                description: """
                    Read parsed branch, ahead/behind counts, and staged, unstaged, and untracked changes once, without raw status duplication. \
                    Omitted cwd uses the app's verified source checkout, or workspace when none exists; returns cwd. Requires Full Mac file \
                    access.
                    """
            ),
            ActionDescriptor(MacGitDiffArgs.self,
                name: "git_diff",
                availability: .files, run: MacGitDiffArgs.local,
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read staged or unstaged changes, or committed patches since a date, optionally limited to a path. Omitted cwd uses the \
                    app's verified source checkout, or workspace when none exists; returns cwd. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacGitLogArgs.self,
                name: "git_log",
                availability: .files, run: MacGitLogArgs.local,
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read commits and changed files across them, optionally since a date. Omitted cwd uses the app's verified source checkout, \
                    or workspace when none exists; returns cwd. With since, the file union covers the entire period even when commit details \
                    reach their limit. Returns per-commit files and has_more coverage. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacRepoDirtySummaryArgs.self,
                name: "repo_dirty_summary",
                availability: .files, run: MacRepoDirtySummaryArgs.local,
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read a combined summary of the branch, changed files, and recent commits. Omitted cwd uses the app's verified source \
                    checkout, or workspace when none exists; returns cwd. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(ShellArgs.self,
                name: "shell",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_shell(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, reach: .person, capabilities: [.processSpawn, .shell, .toolCall],
                description: """
                    Run a shell command via /bin/sh -c. Captures stdout/stderr/exit_code. Requires admitted Full Mac file access. Default cwd \
                    is the canonical workspace, the same root as files mutations; relative cwd starts there. Reach the user's source checkout \
                    only with explicit cwd. Literal commands certified by the shell owner (pwd, df, uname, whoami, uptime, id, date, hostname, \
                    sw_vers, vm_stat, which, lsof, pgrep, sysctl reads, simple git log/status/diff/show) run as confined reads, with no \
                    pipes, quotes or shell syntax; everything else stays write. A pre-launch refusal returns execution:not_run \
                    and effect:none. Default timeout: 120s, max 600s.
                    """
            ),
            ActionDescriptor(BashArgs.self,
                name: "bash",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_shell(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot, executable: "/bin/bash", toolName: "bash")
                },
                toolClass: .write, reach: .person, capabilities: [.processSpawn, .shell, .toolCall],
                description: """
                    Run a command via /bin/bash -c. Default cwd is the canonical workspace; relative cwd starts there. Use explicit cwd for \
                    the user's source checkout. Same read certification and confinement as shell.run; everything else stays write. Pre-launch \
                    refusals return execution:not_run, effect:none. Use bash for arrays, [[ ]] tests and process substitution. Requires Full \
                    Mac file access.
                    """
            ),
            ActionDescriptor(GitArgs.self,
                name: "git",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_git(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Run git with an explicit argv array. Returns stdout/stderr/exit_code. Default cwd is a verified NativeAgent source checkout \
                    when present, otherwise the canonical NativeAgent workspace. Default timeout 60s. Mutating ops remain autonomy-gated.
                    """
            ),
            ActionDescriptor(MacApplyPatchArgs.self,
                name: "apply_patch",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_apply_patch(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Apply a unified diff patch via `git apply` (3-way merge by default inside a Git repository; plain apply outside one). \
                    Writes the patch payload to a tmpfile then runs git apply against it. Returns exit_code + stderr (which contains conflict \
                    info on failure). Default cwd is a verified NativeAgent source checkout when present, otherwise the canonical NativeAgent \
                    workspace.
                    """
            ),
            ActionDescriptor(SwiftBuildArgs.self,
                name: "swift_build",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_swift_package(turn: context.turn, command: "build", input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Run a fixed-argv SwiftPM build. Ordinary modes use NativeAgent's workspace-confined outer wrapper; active Full Mac may \
                    build an explicitly selected external package without that wrapper. A launched run reports swiftpm_sandbox_disabled. \
                    Accepts optional product, target or jobs. TrustCenter, autonomy, audit receipts, and sensitive-path fences still apply.
                    """
            ),
            ActionDescriptor(SwiftTestArgs.self,
                name: "swift_test",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_swift_package(turn: context.turn, command: "test", input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.destructive, .filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Run fixed-argv SwiftPM tests. Ordinary modes use NativeAgent's workspace-confined outer wrapper; active Full Mac may test \
                    an explicitly selected external package without that wrapper. A launched run reports swiftpm_sandbox_disabled. \
                    Accepts optional filter and jobs. TrustCenter, autonomy, audit receipts, and sensitive-path fences still apply.
                    """
            ),
            ActionDescriptor(MacNoArgs.self,
                name: "remote_node_list",
                availability: .files, run: { context, _ in
                    try await context.client.impl_remote_node_list()
                },
                toolClass: .read, reach: .person,
                description: """
                    List explicitly configured MacControl trusted remote effect nodes, their pinned host-key fingerprints, enablement, and \
                    executable allowlists. This is a read-only inventory; remote nodes never own chat, memory, context, or schedules.
                    """
            ),
            ActionDescriptor(RemoteNodeExecuteArgs.self,
                name: "remote_node_execute",
                availability: .files, run: { context, input in
                    try await context.client.impl_remote_node_execute(input: input)
                },
                toolClass: .send, capabilities: [.filesystemWrite, .processSpawn, .remoteEffect, .toolCall],
                description: """
                    Run one argv-shaped command on an explicitly enabled trusted remote node. The node is re-read at effect time, the \
                    executable must exactly match its allowlist, SSH host identity is pinned, output is bounded, and the receipt is returned \
                    with the result. This remains behind Full Mac; standard modes follow their normal autonomy gate, while admitted Full Mac \
                    runs without a per-call prompt.
                    """
            ),
            ActionDescriptor(MacInstallAppArgs.self,
                name: "install_app",
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_install_app(input: input, turn: context.turn, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.destructive, .filesystemWrite, .outsideAppDataWrite, .processSpawn, .systemControl,
                    .toolCall],
                description: """
                    Build, sign, install and launch NativeAgent from source. The installer is handed off after a grace delay. The returned \
                    receipt settles on replacement launch. Read that receipt by id with record.read.
                    """
            ),
            ActionDescriptor(MacRestartAppArgs.self,
                name: "restart_app",
                availability: .files, run: { context, input in
                    return await AppRelaunch.shared.requestRestart(turn: context.turn, dataRoot: context.runtime.dataRoot,
                        reason: input.reason,
                        source: "chat:\(context.surface)"
                    )
                },
                toolClass: .write, capabilities: [.processSpawn, .systemControl, .toolCall],
                description: """
                    Relaunch the installed NativeAgent.app after the originating turn settles or stalls for \(Int(AppRelaunch.stalledTurnSeconds))s. \
                    The returned receipt settles on replacement launch. Read that receipt by id with record.read. Requires admitted Full Mac \
                    file access and has a \(Int(AppRelaunch.cooldownSeconds))-second cooldown.
                    """
            ),
        ]
    }
}
