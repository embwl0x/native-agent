import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActions+Builder.swift` | File, Git, shell, SwiftPM, install, restart and remote nodes |

private struct MacFileExcerptArgs: MacWireArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, "Workspace, docs/, ~/ or absolute path.", required: true)
    static let queryField = DoorFieldDescriptor.string("query", """
        Lines holding every word. With none, nearest gives the closest by meaning. Empty reads consecutive lines. Search \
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
        path = try door.requiredThing(Self.pathField).id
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
        POSIX ERE on text bytes (C locale). Recursion skips symlinks, .git, .build, DerivedData*, node_modules and root .gitignore \
        basename globs. PDF and Word gaps offer files.read. Check coverage before inferring absence.
        """, required: true)
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, "File or folder. Relative paths start in the workspace (default).")
    static let caseSensitiveField = DoorFieldDescriptor.bool("case_sensitive", "Default true. false ignores ASCII case like grep -i.")
    static let maxResultsField = DoorFieldDescriptor.int("max_results", """
        Lines to show (up to 50, 30000 characters and 1 MiB capture outside code). Narrow path or pattern for omitted matches.
        """)
    static let doorFields = [patternField, pathField, caseSensitiveField, maxResultsField]

    let pattern: String
    let path: String?
    let caseSensitive: Bool?
    let maxResults: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        pattern = try door.requiredString(Self.patternField)
        let place = try door.value(Self.pathField)
        path = ThingArgument.id(place.map { ThingArgument.reduced($0, schema: Self.pathField.schema) })
        caseSensitive = try door.bool(Self.caseSensitiveField)
        maxResults = try door.numberLiteral(Self.maxResultsField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.patternField.name] = JSONValue.string(pattern)
        fields[Self.pathField.name] = path.map(JSONValue.string)
        fields[Self.caseSensitiveField.name] = caseSensitive.map(JSONValue.bool)
        fields[Self.maxResultsField.name] = maxResults?.wire
        return fields
    }
}

private struct MacGitStatusArgs: MacWireArgs {
    static let cwdField = DoorFieldDescriptor.string("cwd", """
        Repository path or project://Name. Defaults to the verified source checkout or workspace.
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
        Optional committed history boundary: today means local midnight; otherwise a length like 3h or a Git date. Cannot combine with staged.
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
    static let sinceField = DoorFieldDescriptor.string("since", "Optional history boundary: today means local midnight; otherwise a length like 3h or a Git date.")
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
    static let projectField = DoorFieldDescriptor.string("project", "Project name or * for all, instead of path and limit.")
    static let pushedField = DoorFieldDescriptor.bool("pushed", "With project, compare live branch tips without fetching.")
    static let commitField = DoorFieldDescriptor.string("commit", "ID, short or full, to trace to destination.")
    static let doorFields = [MacGitStatusArgs.cwdField, logLimitField, projectField, pushedField, Projects.Destination.field, commitField]

    let project: String?
    let pushed: Bool?
    let destination: JSONValue?
    let commit: String?

    let cwd: String?
    let logLimit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cwd = try door.string(MacGitStatusArgs.cwdField)
        logLimit = try door.numberLiteral(Self.logLimitField)
        project = try door.string(Self.projectField)
        pushed = try door.bool(Self.pushedField)
        destination = try door.value(Projects.Destination.field)
        commit = try door.string(Self.commitField)
    }

    static func run(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        context.invocation[FileActions.Touch.self]?(context.turn.act, context.tool, .read, nil)
        let destination = try Projects.Destination.read(args.destination)
        if destination != nil && args.pushed == false { throw JobRefusal("A destination checks a live branch. Omit pushed:false.") }
        if let commit = args.commit, destination == nil || !Projects.Git.looksLikeID(commit) {
            throw JobRefusal("I need a destination and a commit ID.")
        }
        guard args.project != nil || args.pushed != nil || destination != nil else { return try await local(context, args) }
        guard let project = args.project, !project.isEmpty, args.cwd == nil, args.logLimit == nil else {
            throw ToolFailureError("Use project (name or *) with optional pushed, or path with optional limit.", effects: .none, code: "bad_input")
        }
        return try await Projects.summary(project, pushed: args.pushed == true, destination: destination, commit: args.commit?.lowercased(), context: context)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[MacGitStatusArgs.cwdField.name] = cwd.map(JSONValue.string)
        fields[Self.logLimitField.name] = logLimit?.wire
        fields[Self.projectField.name] = project.map(JSONValue.string)
        fields[Self.pushedField.name] = pushed.map(JSONValue.bool)
        fields[Projects.Destination.field.name] = destination
        fields[Self.commitField.name] = commit.map(JSONValue.string)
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
    private static func readFiles<Args: MacWireArgs>(_ context: ActionContext, _ args: Args, at path: String?) async throws -> JSONValue {
        context.invocation[FileActions.Touch.self]?(context.turn.act, context.tool, .read, path.map { [$0] })
        return try await Args.local(context, args)
    }

    static func builderActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacFileExcerptArgs.self,
                name: "file_excerpt", answers: FileReading.self,
                availability: .files, run: { try await readFiles($0, $1, at: $1.path) },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read numbered lines of a local text file, or query its whole source for matching complete lines with positions and \
                    coverage. Continue with next unchanged. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacGrepArgs.self,
                name: "grep", answers: GrepMatches.self,
                availability: .files, run: { try await readFiles($0, $1, at: $1.path) },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Search a file or folder recursively by regex, with line numbers. Set case_sensitive:false to ignore ASCII case. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacGitStatusArgs.self,
                name: "git_status", answers: GitStatus.self,
                availability: .files, run: { try await readFiles($0, $1, at: nil) },
                toolClass: .read,
                description: """
                    Read parsed branch, ahead/behind counts, and staged, unstaged, and untracked changes once, without raw status duplication. \
                    Omitted cwd uses the app's verified source checkout, or workspace when none exists. Requires Full Mac file \
                    access.
                    """
            ),
            ActionDescriptor(MacGitDiffArgs.self,
                name: "git_diff", answers: GitDiff.self,
                availability: .files, run: { try await readFiles($0, $1, at: $1.path) },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read staged or unstaged changes, or committed patches since a date, optionally limited to a path. Omitted cwd uses the \
                    app's verified source checkout, or workspace when none exists. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacGitLogArgs.self,
                name: "git_log", answers: GitLog.self,
                availability: .files, run: { try await readFiles($0, $1, at: $1.path) },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read commits and changed files across them, optionally since a date. Omitted cwd uses the app's verified source checkout, \
                    or workspace when none exists. With since, the file union covers the entire period even when commit details \
                    reach their limit. Requires Full Mac file access.
                    """
            ),
            ActionDescriptor(MacRepoDirtySummaryArgs.self,
                name: "repo_dirty_summary", answers: Either<GitStatus, Projects.Answer>.self,
                availability: .files, run: MacRepoDirtySummaryArgs.run,
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                description: """
                    Full Mac. Branch, changes and commits. project lists known folders with activity, remote and unpublished branches. \
                    pushed checks live tips. Other folders show this week's changes.
                    """
            ),
            ActionDescriptor(ShellArgs.self,
                name: "shell", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_shell(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, reach: .person, capabilities: [.processSpawn, .shell, .toolCall],
                description: """
                    Run /bin/sh -c in the workspace or cwd. Requires Full Mac file access. Certified literal reads (pwd, df, uname, \
                    whoami, uptime, id, date, hostname, sw_vers, vm_stat, which, lsof, pgrep, sysctl reads, simple git log/status/diff/show) \
                    run confined. Pipes, quotes and other commands count as writes. For names or matching lines use files.list or files.grep.
                    """
            ),
            ActionDescriptor(ShellArgs.self,
                name: "bash", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_shell(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot, executable: "/bin/bash", toolName: "bash")
                },
                toolClass: .write, reach: .person, capabilities: [.processSpawn, .shell, .toolCall],
                description: """
                    Run /bin/bash -c for arrays, [[ ]] or process substitution. Same workspace, Full Mac file access and confined reads \
                    as shell.run. Other commands count as writes.
                    """
            ),
            ActionDescriptor(GitArgs.self,
                name: "git", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_git(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Run git with an explicit argv array. Default cwd is a verified NativeAgent source checkout \
                    when present, otherwise the canonical NativeAgent workspace. Default timeout 60s. Mutating ops remain autonomy-gated.
                    """
            ),
            ActionDescriptor(MacApplyPatchArgs.self,
                name: "apply_patch", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    context.invocation[FileActions.Touch.self]?(context.turn.act, context.tool, .write, nil)
                    return await ToolDispatcher.impl_apply_patch(turn: context.turn, input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Apply a unified diff patch via `git apply` (3-way merge by default inside a Git repository; plain apply outside one). \
                    On failure stderr holds the conflicts. Default cwd is a verified NativeAgent source checkout when present, otherwise the canonical NativeAgent \
                    workspace.
                    """
            ),
            ActionDescriptor(SwiftBuildArgs.self,
                name: "swift_build", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_swift_package(turn: context.turn, command: "build", input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Build a Swift package; fixed-argv SwiftPM. Ordinary modes use NativeAgent's workspace-confined outer wrapper; active Full Mac may \
                    build an explicitly selected external package without that wrapper. A launched run reports swiftpm_sandbox_disabled. \
                    Accepts optional product, target or jobs. TrustCenter, autonomy, audit receipts, and sensitive-path fences still apply.
                    """
            ),
            ActionDescriptor(SwiftTestArgs.self,
                name: "swift_test", answers: ProcessRun.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_swift_package(turn: context.turn, command: "test", input: input, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.destructive, .filesystemWrite, .outsideAppDataWrite, .processSpawn, .shell, .toolCall],
                description: """
                    Test a Swift package; fixed-argv SwiftPM. Ordinary modes use NativeAgent's workspace-confined outer wrapper; active Full Mac may test \
                    an explicitly selected external package without that wrapper. A launched run reports swiftpm_sandbox_disabled. \
                    Accepts optional filter and jobs. TrustCenter, autonomy, audit receipts, and sensitive-path fences still apply.
                    """
            ),
            ActionDescriptor(MacNoArgs.self,
                name: "remote_node_list", answers: RemoteNodes.self,
                availability: .files, run: { context, _ in
                    try await context.client.impl_remote_node_list()
                },
                toolClass: .read, reach: .person,
                description: """
                    List the other computers I can run commands on; explicitly configured MacControl trusted remote effect nodes. This is a read-only inventory; remote nodes never own chat, memory, context, or schedules.
                    """
            ),
            ActionDescriptor(RemoteNodeExecuteArgs.self,
                name: "remote_node_execute", answers: RemoteRun.self,
                availability: .files, run: { context, input in
                    try await context.client.impl_remote_node_execute(input: input)
                },
                toolClass: .send, capabilities: [.filesystemWrite, .processSpawn, .remoteEffect, .toolCall],
                description: """
                    Run a command on another computer; one argv-shaped command on an explicitly enabled trusted remote node. The node is re-read at effect time, the \
                    executable must exactly match its allowlist, SSH host identity is pinned, output is bounded, and the receipt is returned \
                    with the result. This remains behind Full Mac; standard modes follow their normal autonomy gate, while admitted Full Mac \
                    runs without a per-call prompt.
                    """
            ),
            ActionDescriptor(MacInstallAppArgs.self,
                name: "install_app", answers: AppLaunchPending.self,
                availability: .files, run: { context, input in
                    await ToolDispatcher.impl_install_app(input: input, turn: context.turn, dataRoot: context.runtime.dataRoot)
                },
                toolClass: .write, capabilities: [.destructive, .filesystemWrite, .outsideAppDataWrite, .processSpawn, .systemControl,
                    .toolCall],
                description: """
                    Install NativeAgent from source; build, sign, install and launch. The installer is handed off after a grace delay. The returned \
                    receipt settles on replacement launch. Read that receipt by id with record.read.
                    """
            ),
            ActionDescriptor(MacRestartAppArgs.self,
                name: "restart_app", answers: AppLaunchPending.self,
                availability: .files, run: { context, input in
                    return await AppRelaunch.shared.requestRestart(turn: context.turn, dataRoot: context.runtime.dataRoot,
                        reason: input.reason,
                        source: "chat:\(context.surface)"
                    )
                },
                toolClass: .write, capabilities: [.processSpawn, .systemControl, .toolCall],
                description: """
                    Restart NativeAgent; relaunches the installed app after the originating turn settles or stalls for \(Int(AppRelaunch.stalledTurnSeconds))s. \
                    The returned receipt settles on replacement launch. Read that receipt by id with record.read. Requires admitted Full Mac \
                    file access and has a \(Int(AppRelaunch.cooldownSeconds))-second cooldown.
                    """
            ),
        ]
    }
}
