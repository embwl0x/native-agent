import Darwin
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import AppKit
import NativeAgentShared
import ProviderRouting
import MindCore
// Blueprint: | `ToolDispatcher+BuilderProcess.swift` | Checked workspace and required SwiftPM shim admission before process launch; environment (the user's login PATH, as their terminal finds programs) and confinement |
extension ToolDispatcher {
    private static let swiftPMSandboxFlag = "--disable-sandbox"
    static let defaultDisableSwiftPMSandbox = true
    static let swiftPMSandboxField = DoorFieldDescriptor.bool("disable_swiftpm_sandbox", """
        Defaults to \(defaultDisableSwiftPMSandbox). With NativeAgent's outer wrapper, SwiftPM's manifest sandbox is disabled because the profiles \
        cannot nest. \
        Without the wrapper, false keeps SwiftPM's manifest sandbox enabled and true disables it.
        """).nullable()
    static func sbplEscapeLiteral(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
    static func builderSwiftPMShimScript(realSwiftPath: String) -> String {
        """
        #!/bin/sh
        # NativeAgent builder shim — generated, do not edit.
        # sandbox-exec cannot nest, so SwiftPM's own manifest sandbox must be off
        # while NativeAgent's outer profile provides the confinement.
        real='\(realSwiftPath)'
        case "$1" in
          build|test|run|package)
            sub="$1"
            shift
            for a in "$@"; do
              if [ "$a" = "\(swiftPMSandboxFlag)" ]; then
                exec "$real" "$sub" "$@"
              fi
            done
            exec "$real" "$sub" \(swiftPMSandboxFlag) "$@"
            ;;
        esac
        exec "$real" "$@"
        """
    }
    static func builderRealSwiftPath() throws -> String {
        let path = "/usr/bin/swift"
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw ToolFailureError("The required Swift driver is not executable.", effects: .none,
                owner: path, code: "builder_swift_unavailable", instruction: """
                    Repair the selected Xcode command-line toolchain before launching the sandboxed command.
                    """)
        }
        return path
    }
    static func builderSwiftPMShimDirectory() throws -> URL {
        let realSwift = try builderRealSwiftPath()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent(InstallPaths.current.name("nativeagent-swiftpm-shim"), isDirectory: true)
        let shim = dir.appendingPathComponent("swift", isDirectory: false)
        let script = builderSwiftPMShimScript(realSwiftPath: realSwift)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        if fm.fileExists(atPath: shim.path) {
            let existing = try String(contentsOf: shim, encoding: .utf8)
            if existing == script, fm.isExecutableFile(atPath: shim.path) { return dir }
        }
        let staged = dir.appendingPathComponent("swift.staged-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staged) }
        try script.write(to: staged, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        if fm.fileExists(atPath: shim.path) {
            _ = try fm.replaceItemAt(shim, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: shim)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        return dir
    }
    static func builderSandboxProfile(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> String {
        let writableRoots = builderAllowedRoots(dataRoot: dataRoot)
            .map { #"          (subpath "\#(Self.sbplEscapeLiteral($0.path))")"# }
            .joined(separator: "\n")
        let home = Self.sbplEscapeLiteral(
            URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path)
        var seenTrustPaths = Set<String>()
        let trustRules = builderWriteDeniedSubtrees(dataRoot: dataRoot).compactMap { url -> String? in
            let path = url.path
            guard seenTrustPaths.insert(path).inserted else { return nil }
            return #"        (deny file-write* (subpath "\#(Self.sbplEscapeLiteral(path))"))"#
        }.joined(separator: "\n")
        return """
        (version 1)
        (allow default)
        \(Self.sbplAutomationDenials)
        (deny file-write*)
        (allow file-write*
        \(writableRoots)
          (subpath "/tmp")
          (subpath "/private/tmp")
          (subpath "/private/var/folders")
          (subpath "\(home)/Library/Caches")
          (subpath "\(home)/Library/Developer")
          (subpath "\(home)/.swiftpm")
          (subpath "\(home)/.cache")
          (literal "/dev/null"))
        \(trustRules)
        """
    }
    static func builderDeveloperSandboxProfile(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> String {
        let workspace = builderWorkspaceRoot(dataRoot: dataRoot)
            .standardizedFileURL.resolvingSymlinksInPath().path
        var seen = Set<String>()
        let denyRules = builderDeveloperProtectedRoots(dataRoot: dataRoot).compactMap { path -> String? in
            guard seen.insert(path).inserted else { return nil }
            return #"        (deny file-write* (subpath "\#(Self.sbplEscapeLiteral(path))"))"#
        }.joined(separator: "\n")
        let trustPath = dataRoot.appendingPathComponent("trust", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        return """
        (version 1)
        (allow default)
        \(Self.sbplAutomationDenials)
        \(denyRules)
        (allow file-write* (subpath "\(Self.sbplEscapeLiteral(workspace))"))
        (deny file-write* (subpath "\(Self.sbplEscapeLiteral(trustPath))"))
        """
    }
    static let sbplAutomationDenials = """
        (deny appleevent-send)
        (deny mach-lookup (global-name "com.apple.coreservices.appleevents"))
        (deny mach-lookup (global-name "com.apple.appleeventsd"))
    """
    enum BuilderShellSandboxMode: String, Sendable {
        case readOnly = "read_only"
        case lockedDown = "locked_down"
        case workspaceWrite = "workspace_write"
        case developerFullMac = "developer_full_mac"
        case off
    }
    static let builderYoloPermissionLevels: Set<String> = [
        "full_mac_os",
    ]
    static func builderShellSandboxMode(
        dataRoot: URL
    ) async throws -> BuilderShellSandboxMode {
        try await builderShellPolicy(dataRoot: dataRoot).mode
    }

    private static func builderShellPolicy(dataRoot: URL) async throws -> (mode: BuilderShellSandboxMode, fullMac: Bool) {
        let policy = try await TrustCenter(
            dataRoot: dataRoot
        ).loadTrustPolicyChecked()
        var permissionLevel = "balanced"
        if case .string(let raw)? = policy["permissionLevel"] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { permissionLevel = trimmed }
        }
        if permissionLevel == "strict" {
            return (.lockedDown, false)
        }
        if Self.builderYoloPermissionLevels.contains(permissionLevel), PermissionLaw.posture(policy) == .fullMac {
            return (.off, true)
        }
        if case .bool(true)? = policy["developerMode"] {
            return (.developerFullMac, false)
        }
        if case .object(let sec)? = policy["securityPolicy"],
           case .bool(let enabled)? = sec["shellSandboxEnabled"] {
            return (enabled ? .workspaceWrite : .off, false)
        }
        return (.workspaceWrite, false)
    }
    private struct DirectoryRefusal: LocalizedError {
        let reason: String
        let detail: String
        var errorDescription: String? { detail }
    }

    struct BuilderLaunch: Sendable {
        let mode: BuilderShellSandboxMode
        let executable: String
        let arguments: [String]
        let commandArguments: [String]
        let swiftPMSandboxDisabled: Bool?
        let cwd: String
        let pathPrefix: String?
        let environment: [String: String]?
    }
    static func builderLaunch(turn: Turn, executable: String, args: [String], cwd: String, dataRoot: URL,
        readWords: [String]? = nil, disableSwiftPMSandbox: Bool? = nil) async throws -> BuilderLaunch {
        _ = try NativeAgentWorkspaceRoot.prepare(dataRoot: dataRoot)
        let (mode, fullMac) = try await builderShellPolicy(dataRoot: dataRoot)
        let directory = builderNormalizeCwd(cwd, dataRoot: dataRoot, allowOutsideWorkspace: mode == .off, fullMacLaunch: fullMac)
        if let reason = directory.rejection { throw DirectoryRefusal(reason: reason, detail: directory.detail ?? reason) }
        let resolvedCwd = directory.path
        if let readWords {
            let read = try FileReadSourceMaterial.shellReadLaunch(words: readWords, cwd: resolvedCwd, dataRoot: dataRoot, turn: turn)
            return BuilderLaunch(mode: .readOnly, executable: "/usr/bin/sandbox-exec", arguments: read.arguments,
                                 commandArguments: args, swiftPMSandboxDisabled: nil,
                                 cwd: resolvedCwd, pathPrefix: nil, environment: read.environment)
        }
        let swiftPMSandboxDisabled = disableSwiftPMSandbox.map { mode != .off || $0 }
        var commandArguments = args
        if swiftPMSandboxDisabled == true { commandArguments.insert(swiftPMSandboxFlag, at: 2) }
        guard mode != .off else {
            return BuilderLaunch(mode: mode, executable: executable, arguments: commandArguments,
                                 commandArguments: commandArguments, swiftPMSandboxDisabled: swiftPMSandboxDisabled,
                                 cwd: resolvedCwd, pathPrefix: nil, environment: nil)
        }
        let profile = mode == .developerFullMac ? builderDeveloperSandboxProfile(dataRoot: dataRoot) : builderSandboxProfile(dataRoot: dataRoot)
        let shim = try builderSwiftPMShimDirectory()
        return BuilderLaunch(mode: mode, executable: "/usr/bin/sandbox-exec", arguments: ["-p", profile, executable] + commandArguments,
                             commandArguments: commandArguments, swiftPMSandboxDisabled: swiftPMSandboxDisabled,
                             cwd: resolvedCwd, pathPrefix: shim.path, environment: nil)
    }
    static func runShellLikeProcess(
        turn: Turn,
        toolName: String,
        executable: String,
        args: [String],
        cwd: String,
        timeoutSeconds: Int,
        sourcePayloadForAudit: String? = nil,
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        disableSwiftPMSandbox: Bool? = nil,
        environmentOverride: [String: String]? = nil,
        closeStandardInput: Bool = false,
        reapDescendantsOnExit: Bool = false,
        exitIsAnswer: Bool = false,
        outlives: Bool = false,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async -> JSONValue {
        let runId = UUID().uuidString
        let started = Date()
        if let held = ([executable] + args).first(where: { $0.contains("\0") }) {
            let at = held.distance(from: held.startIndex, to: held.firstIndex(of: "\0") ?? held.startIndex)
            return ChatToolOutcome.failure(error: ToolFailureError(
                "The command holds a NUL character at offset \(at); a process argument ends at one, so it cannot be launched whole. Nothing ran.",
                effects: .none, code: "nul_in_command", status: .refused,
                instruction: "Send the command without the NUL; for binary bytes write a file and name it.", recovery: .correctArguments),
                tool: toolName, effects: ToolFailureError.Effects.none)
        }
        let readWords = ["shell", "bash"].contains(toolName)
            ? sourcePayloadForAudit.flatMap { AuthoredToolEffects.shellReadOnlyWords(["cmd": .string($0)]) } : nil
        let launch: BuilderLaunch
        do {
            launch = try await builderLaunch(turn: turn, executable: executable, args: args, cwd: cwd, dataRoot: dataRoot,
                                                     readWords: readWords, disableSwiftPMSandbox: disableSwiftPMSandbox)
        } catch let refusal as DirectoryRefusal {
            return shellInvalidDirectoryReceipt(refusal, toolName: toolName, runId: runId, started: started, cwd: cwd,
                executable: executable, args: args, dataRoot: dataRoot)
        } catch { return ChatToolOutcome.failure(error: error, tool: toolName, effects: ToolFailureError.Effects.none) }
        let clampedTimeout = builderEffectiveTimeoutSeconds(timeoutSeconds)
        let sandboxMode = launch.mode, resolvedCwd = launch.cwd
        let sandboxed = sandboxMode != .off
        let sourcePayload = launch.swiftPMSandboxDisabled == nil ? sourcePayloadForAudit : launch.commandArguments.joined(separator: " ")
        let (process, resolvedCompatRewrites) = await configureShellProcess(turn: turn, launch: launch, resolvedCwd: resolvedCwd,
            environmentOverride: environmentOverride, closeStandardInput: closeStandardInput)
        @Sendable func spawnFailure(_ error: any Error) -> JSONValue {
            shellSpawnFailure(error, toolName: toolName, runId: runId, started: started, resolvedCwd: resolvedCwd,
                executable: executable, args: launch.commandArguments, sandboxed: sandboxed, dataRoot: dataRoot)
        }
        let outputCapture: InvokeOutputCapture
        do {
            outputCapture = try InvokeOutputCapture(process: process,
                stdoutCap: 16 * 1024 * 1024, stderrCap: 16 * 1024 * 1024, onStdoutLine: onStdoutLine)
        } catch {
            return await settle { spawnFailure(error) }
        }
        let work = SubprocessWork(process)
        @Sendable func receipt(_ exit: SubprocessWork.Exit) -> JSONValue {
            let output = outputCapture.finish(appendTruncationNotes: false)
            if let error = exit.launchError {
                return spawnFailure(ToolFailureError(error, effects: .none, code: "spawn_failed"))
            }
            let pipeTruncated = outputCapture.truncated
            return shellExitReceipt(exit, toolName: toolName, runId: runId, started: started, clampedTimeout: clampedTimeout,
                resolvedCwd: resolvedCwd, executable: executable, args: launch.commandArguments, stdoutText: output.stdout, stderrText: output.stderr,
                pipeTruncated: pipeTruncated, sandboxed: sandboxed, sandboxMode: sandboxMode, sourcePayloadForAudit: sourcePayload,
                resolvedCompatRewrites: resolvedCompatRewrites, swiftPMSandboxDisabled: exit.launched ? launch.swiftPMSandboxDisabled : nil,
                dataRoot: dataRoot, exitIsAnswer: exitIsAnswer)
        }
        guard outlives else {
            return await work.run(timeoutSeconds: clampedTimeout, reapDescendantsOnExit: reapDescendantsOnExit) { receipt($0) }
        }
        return await BodyCommands.shared.run(runId, command: sourcePayloadForAudit ?? launch.commandArguments.joined(separator: " "),
            tool: toolName, cwd: resolvedCwd, turn: turn, waiting: clampedTimeout, output: outputCapture, work: work) {
            await work.run(reapDescendantsOnExit: reapDescendantsOnExit) { receipt($0) }
        }
    }

    private static func shellInvalidDirectoryReceipt(_ refusal: DirectoryRefusal, toolName: String, runId: String, started: Date, cwd: String,
        executable: String, args: [String], dataRoot: URL) -> JSONValue {
        let auditEntry: [String: Any] = [
            "toolName": toolName,
            "runId": runId,
            "createdAt": NativeTimestampFormat.plainZulu(started),
            "completedAt": NativeTimestampFormat.plainZulu(Date()),
            "status": "failed_pre_spawn",
            "reason": refusal.reason,
            "cwd_requested": cwd,
            "workspace_root": builderWorkspaceRoot(dataRoot: dataRoot).path,
            "executable": executable,
            "args": args,
            "outer_sandbox_policy": "policy",
        ]
        let (auditURL, auditErr) = builderWriteAudit(runId: runId, entry: auditEntry, dataRoot: dataRoot)
        var env: [String: JSONValue] = [
            "status": .string("failed"),
            "effects": .string("none"),
            "tool": .string(toolName),
            "reason": .string(refusal.reason),
            "execution": .string("not_run"),
            "effect": .string("none"),
            "detail": .string(refusal.detail + " Nothing ran."),
            "remedy": .object(["kind": .string("correct_arguments"),
                "instruction": .string("Choose an existing directory inside workspace_root for cwd.")]),
            "cwd_requested": .string(cwd),
            "workspace_root": .string(builderWorkspaceRoot(dataRoot: dataRoot).path),
            "source_checkout_available": .bool(builderSourceRepoRoot(dataRoot: dataRoot) != nil),
            "run_id": .string(runId),
            "audit_path": .string(auditURL.path),
            "outer_sandbox_policy": .string("policy"),
        ]
        if let auditErr { env["audit_error"] = .string(auditErr) }
        return .object(env)
    }

    private static func configureShellProcess(turn: Turn, launch: BuilderLaunch, resolvedCwd: String,
        environmentOverride: [String: String]?, closeStandardInput: Bool) async -> (ManagedProcess, [String]) {
        let process = ManagedProcess()
        process.life = turn.enclosingCall
        process.executableURL = URL(fileURLWithPath: launch.executable)
        process.arguments = launch.arguments
        var env = launch.environment ?? environmentOverride ?? {
            var own = ManagedProcess.agentEnvironment()
            if case .success(let login) = AgentHostCommandLines.loginEnvironment, let path = login["PATH"] { own["PATH"] = path }
            return own
        }()
        var effectiveCompatRewrites: [String] = []
        if launch.mode != .readOnly {
            let developerDirectory = await Self.builderSelectedDeveloperDirectory(environment: env)
            let developerPromptPolicy = Self.builderEnvironmentSuppressingDeveloperToolsPrompt(
                environment: env,
                selectedDeveloperDirectory: developerDirectory
            )
            env = developerPromptPolicy.environment
            if developerPromptPolicy.suppressed {
                effectiveCompatRewrites.append(
                    "suppressed interactive Apple developer-tools install prompt; install Xcode Command Line Tools manually to use Apple toolchain shims"
                )
            }
        }
        let resolvedCompatRewrites = effectiveCompatRewrites
        if let shimDir = launch.pathPrefix {
            let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = shimDir + ":" + existingPath
        }
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: resolvedCwd)
        if closeStandardInput { process.standardInput = FileHandle.nullDevice }
        process.qualityOfService = .utility
        return (process, resolvedCompatRewrites)
    }

    private static func shellSpawnFailure(_ error: any Error, toolName: String, runId: String, started: Date, resolvedCwd: String,
        executable: String, args: [String], sandboxed: Bool, dataRoot: URL) -> JSONValue {
        let spawnAudit: [String: Any] = [
            "toolName": toolName,
            "runId": runId,
            "createdAt": NativeTimestampFormat.plainZulu(started),
            "completedAt": NativeTimestampFormat.plainZulu(Date()),
            "status": "failed_pre_spawn",
            "reason": "spawn_failed",
            "detail": ChatToolOutcome.errorMessage(error),
            "cwd": resolvedCwd,
            "executable": executable,
            "args": args,
            "sandboxed": sandboxed,
            "outer_sandbox_policy": "policy",
        ]
        let (auditURL, auditErr) = builderWriteAudit(runId: runId, entry: spawnAudit, dataRoot: dataRoot)
        var env = Self.builderFailureFields(error,
            tool: toolName, reason: "spawn_failed", effects: .none,
            owner: "process launch for \(executable) in \(resolvedCwd)",
            instruction: "Repair the reported executable, working-directory or pipe error before another command. Nothing ran.")
        env.merge([
            "execution": .string("not_run"),
            "effect": .string("none"),
            "run_id": .string(runId),
            "sandboxed": .bool(sandboxed),
            "outer_sandbox_policy": .string("policy"),
            "audit_path": .string(auditURL.path),
        ], uniquingKeysWith: { _, receipt in receipt })
        if let auditErr { env["audit_error"] = .string(auditErr) }
        return .object(env)
    }

    private static func shellExitReceipt(_ exit: SubprocessWork.Exit, toolName: String, runId: String, started: Date, clampedTimeout: Int,
        resolvedCwd: String, executable: String, args: [String], stdoutText: String, stderrText: String, pipeTruncated: Bool,
        sandboxed: Bool, sandboxMode: BuilderShellSandboxMode, sourcePayloadForAudit: String?, resolvedCompatRewrites: [String],
        swiftPMSandboxDisabled: Bool?, dataRoot: URL, exitIsAnswer: Bool) -> JSONValue {
        let exitCode = exit.code
        let durationMs = Int(Date().timeIntervalSince(started) * 1000)
        let timeoutIsAnswer = exitIsAnswer && exit.launched && exit.timedOut
        let status = exit.terminationError != nil ? "failed" : exit.stopped && !timeoutIsAnswer ? "stopped" : exitIsAnswer || exitCode == 0
            ? "completed" : "failed"
        var auditEntry: [String: Any] = [
            "toolName": toolName,
            "runId": runId,
            "createdAt": NativeTimestampFormat.plainZulu(started),
            "completedAt": NativeTimestampFormat.plainZulu(Date()),
            "status": status,
            "durationMs": durationMs,
            "timeoutSecondsEffective": clampedTimeout,
            "timedOut": exit.timedOut,
            "exitCode": Int(exitCode),
            "processExitCode": Int(exitCode),
            "cwd": resolvedCwd,
            "executable": executable,
            "args": args,
            "stdout_len": stdoutText.count,
            "stderr_len": stderrText.count,
            "stdout": stdoutText,
            "stderr": stderrText,
            "pipe_truncated": pipeTruncated,
            "sandboxed": sandboxed,
            "sandbox_mode": sandboxMode.rawValue,
            "outer_sandbox_policy": "policy",
        ]
        if let signal = exit.signal { auditEntry["signal"] = Int(signal) }
        if let error = exit.terminationError { auditEntry["terminationError"] = error }
        if let sourcePayloadForAudit { auditEntry["sourcePayload"] = sourcePayloadForAudit }
        if let swiftPMSandboxDisabled { auditEntry["swiftpm_sandbox_disabled"] = swiftPMSandboxDisabled }
        if exit.stopped { auditEntry["reason"] = exit.timedOut ? "watchdog_timeout" : "stopped" }
        if !resolvedCompatRewrites.isEmpty {
            auditEntry["compat_rewrites"] = resolvedCompatRewrites
        }
        let (auditURL, auditErr) = builderWriteAudit(runId: runId, entry: auditEntry, dataRoot: dataRoot)
        let (envStdout, envStdoutTruncated) = ToolDispatcher.headTailPreserve(
            stdoutText, headBudget: 65_536, tailBudget: 196_608)
        let (envStderr, envStderrTruncated) = ToolDispatcher.headTailPreserve(
            stderrText, headBudget: 65_536, tailBudget: 196_608)
        var run = ProcessRun(stdout: envStdout, stderr: envStderr, exitCode: Int(exitCode), timedOut: exit.timedOut, cwd: resolvedCwd, runId: runId,
            tool: toolName, durationMs: durationMs, timeoutSecondsEffective: clampedTimeout, ran: exit.launched, sandboxed: sandboxed,
            sandboxMode: sandboxMode.rawValue, swiftpmSandboxDisabled: swiftPMSandboxDisabled, auditPath: auditURL.path, auditError: auditErr)
        var receipt: [String: JSONValue] = ["execution": .string(exit.launched ? "executed" : "not_run")]
        if exitIsAnswer {
            if let signal = exit.signal {
                run.signal = Int(signal)
                run.summary = "Ran · signal \(signal)"
            } else {
                run.summary = exit.launched ? "Ran · exit \(exitCode)" : "Stopped before launch"
            }
        }
        if let error = exit.terminationError {
            receipt["reason"] = .string("process_termination_incomplete")
            receipt["effects"] = .string("unknown")
            run.detail = error
            receipt["remedy"] = Repair.reconcile(instruction: "Inspect the command's existing effects and repair its process group before repeating work.",
                nextCall: .object(["tool": .string("app"), "input": .object(["find": .string("shell")])]))
        } else if exit.timedOut {
            if !exitIsAnswer { receipt["reason"] = .string("watchdog_timeout") }
            run.detail = """
                The process exceeded the effective \(clampedTimeout)-second builder timeout and its owned process group was terminated. \
                Check what changed before retrying. If a native action handles the remaining work, use its receipt.
                """
        } else if exit.stopped {
            receipt["reason"] = .string("stopped")
            run.detail = exit.launched
                ? "Stopped the owned process group. Captured output is saved in the audit; any changes already made remain."
                : "Stopped before launch. Nothing ran."
        } else if exit.launched, exitCode != 0, exit.signal == nil,
                  stderrText.split(whereSeparator: \.isNewline).contains(where: { line in
                      (line.contains("xcrun:") || line.contains("xcode-select:"))
                          && (line.contains(unavailableDeveloperDirectory) || line.contains("No developer tools were found")
                              || line.contains("invalid active developer path") || line.contains("unable to get active developer directory"))
                  }) {
            run.detail = "The command ran and failed because this Mac has no usable developer tools selected. Install the Command Line Tools or select an installed Xcode."
        }
        if !resolvedCompatRewrites.isEmpty { run.compatRewrites = resolvedCompatRewrites }
        if envStdoutTruncated || envStderrTruncated || pipeTruncated { run.truncated = true }
        return run.told(status: status, receipt)
    }
}
