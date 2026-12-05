import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import AppKit
import NativeAgentShared
import DeskCore
import MacNerves
import ProviderRouting
import MindCore
import Dispatch
// Blueprint: | `SwiftToolDispatcher+BuilderInstaller.swift` | Installer launch, helper lifetime and settlement |
extension SwiftToolDispatcher {
    static func impl_install_app(input: MacInstallAppArgs, turn: Turn, dataRoot: URL) async -> JSONValue {
        let runId = UUID().uuidString
        let receipt = AppRelaunch.Receipt(runID: runId, turn: turn, action: "app.install", dataRoot: dataRoot)
        let started = Date()
        guard let repo = builderSourceRepoRoot(dataRoot: dataRoot) else {
            return builderSourceCheckoutRequiredEnvelope(tool: "install_app", dataRoot: dataRoot)
        }
        let script = repo
            .appendingPathComponent("script", isDirectory: true)
            .appendingPathComponent("install_app.sh")
        let reason = input.reason.trimmedNonEmpty ?? "unspecified"
        let delay = input.startDelaySeconds ?? AppRelaunch.terminateGraceSeconds
        let logURL = dataRoot
            .appendingPathComponent("builder_audit", isDirectory: true)
            .appendingPathComponent("\(runId)-install_app.log")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return await settle {
                let auditEntry: [String: Any] = [
                    "toolName": "install_app",
                    "runId": runId,
                    "createdAt": NativeTimestampFormat.plainZulu(started),
                    "completedAt": NativeTimestampFormat.plainZulu(Date()),
                    "status": "failed_pre_spawn",
                    "reason": "script_missing",
                    "script": script.path,
                    "outer_sandbox_policy": "forced_off",
                ]
                let (auditURL, auditErr) = builderWriteAudit(runId: runId, entry: auditEntry, dataRoot: dataRoot)
                var env: [String: JSONValue] = [
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "tool": .string("install_app"),
                    "reason": .string("script_missing"),
                    "detail": .string("The install script is missing at script_path, so nothing ran."),
                    "script_path": .string(script.path),
                    "runId": .string(runId),
                    "audit_path": .string(auditURL.path),
                ]
                if let auditErr { env["audit_error"] = .string(auditErr) }
                return .object(env)
            }
        }
        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return await settle {
                let auditEntry: [String: Any] = [
                    "toolName": "install_app",
                    "runId": runId,
                    "createdAt": NativeTimestampFormat.plainZulu(started),
                    "completedAt": NativeTimestampFormat.plainZulu(Date()),
                    "status": "failed_pre_spawn",
                    "reason": "log_dir_create_failed",
                    "detail": String(describing: error),
                    "outer_sandbox_policy": "forced_off",
                ]
                let (auditURL, auditErr) = builderWriteAudit(runId: runId, entry: auditEntry, dataRoot: dataRoot)
                var env = Self.builderFailureFields(error,
                    tool: "install_app", reason: "log_dir_create_failed", effects: .none,
                    owner: logURL.deletingLastPathComponent().path,
                    instruction: "Repair the installer log directory's reported storage error. The installer did not launch.")
                env.merge([
                    "runId": .string(runId),
                    "audit_path": .string(auditURL.path),
                ], uniquingKeysWith: { _, receipt in receipt })
                if let auditErr { env["audit_error"] = .string(auditErr) }
                return .object(env)
            }
        }
        @Sendable func entry(_ status: String, detail: String? = nil) -> [String: Any] {
            var audit: [String: Any] = [
                "toolName": "install_app",
                "runId": runId,
                "createdAt": NativeTimestampFormat.plainZulu(started),
                "status": status,
                "reason": reason,
                "script": script.path,
                "repo": repo.path,
                "log_path": logURL.path,
                "start_delay_seconds": delay,
                "detached": true,
                "sandboxed": false,
                "sandbox_mode": "off",
                "outer_sandbox_policy": "forced_off",
            ]
            if status != "running" { audit["completedAt"] = NativeTimestampFormat.plainZulu(Date()) }
            audit["detail"] = detail
            return audit
        }
        let auditURL = logURL.deletingLastPathComponent().appendingPathComponent("\(runId).json")
        let pid: pid_t
        do {
            let running = TurnTraceRedactor.redactValue(JSONValue(fromFoundation: entry("running"))).mapStrings(builderAuditText)
            try running.serializedData(pretty: true).write(to: auditURL, options: .atomic)
            guard !Task.isCancelled else { throw CancellationError() }
            guard let executable = Bundle.main.executablePath else {
                throw CocoaError(.fileNoSuchFile)
            }
            try await receipt.begin(turn: turn, auditURL: auditURL)
            do {
                try Task.checkCancellation()
                pid = try AppRelaunch.spawnDetached(argv: [executable, "--nativeagent-install-helper",
                    repo.path, script.path, logURL.path, auditURL.path, String(delay), receipt.argument, dataRoot.path])
            } catch {
                await receipt.endBeforeLaunch(stopped: error is CancellationError)
                throw error
            }
        } catch {
            let stopped = error is CancellationError
            return await settle {
                let (auditURL, auditErr) = builderWriteAudit(runId: runId,
                    entry: entry(stopped ? "stopped" : "failed", detail: String(describing: error)), dataRoot: dataRoot)
                var env = Self.builderFailureFields(error,
                    tool: "install_app", reason: "spawn_failed", effects: .none,
                    owner: "installer helper at \(Bundle.main.executablePath ?? "missing executable"); audit at \(auditURL.path)",
                    instruction: "Repair the installer helper's reported audit or launch error. The installer did not launch.")
                if stopped {
                    env["status"] = .string("stopped")
                    env["reason"] = .string("stopped_before_spawn")
                    env["failure_code"] = .string("stopped_before_spawn")
                    env["detail"] = .string("Stopped before the installer helper launched. Nothing ran.")
                }
                env.merge([
                    "runId": .string(runId),
                    "audit_path": .string(auditURL.path),
                ], uniquingKeysWith: { _, receipt in receipt })
                if let auditErr { env["audit_error"] = .string(auditErr) }
                return .object(env)
            }
        }
        return .object(receipt.pending(auditURL: auditURL).merging([
            "tool": .string("install_app"),
            "pid": .int(Int64(pid)),
            "reason": .string(reason),
            "script_path": .string(script.path),
            "log_path": .string(logURL.path),
            "audit_path": .string(auditURL.path),
            "start_delay_seconds": .double(delay),
            "detached": .bool(true),
            "sandboxed": .bool(false),
            "sandbox_mode": .string("off"),
            "outer_sandbox_policy": .string("forced_off"),
            "note": .string("""
                Installation handed to helper PID \(pid). It owns the start delay, installer and terminal audit at audit_path; stopping this \
                conversation does not abort it.
                """),
        ]) { _, value in value })
    }
    /// Keep the executable entry synchronous: SwiftUI App.main never returns, so an async entry would monopolize the main actor and block launch work. Helper
    /// mode has no UI and waits for its own task before exiting.
    public static func runScheduledInstallerHelperIfRequestedBlocking() -> Bool {
        guard CommandLine.arguments.dropFirst().first == "--nativeagent-install-helper" else { return false }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await runScheduledInstallerHelperIfRequested()
            done.signal()
        }
        done.wait()
        return true
    }
    /// Executable-only mode, before runtime startup. The accepted install has its own process owner; app shutdown does not cancel it. Sending a stop signal to
    /// this helper is the separate explicit abort boundary.
    static func runScheduledInstallerHelperIfRequested() async -> Bool {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--nativeagent-install-helper" else { return false }
        guard args.count == 9,
              let receipt = AppRelaunch.Receipt(argument: args[7], action: "app.install", dataRoot: URL(fileURLWithPath: args[8]))
        else { return true }
        let auditURL = URL(fileURLWithPath: args[5])
        let originalAudit: [String: JSONValue]
        do {
            originalAudit = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: auditURL))
        } catch {
            await receipt.endHandoff(stopped: false, beforeLaunch: true, effects: .none,
                detail: "The installer did not start because its audit could not be read: " + error.localizedDescription)
            return true
        }
        let process = ManagedProcess()
        let work = SubprocessWork(process)
        let startDelay = Task {
            guard let delay = Double(args[6]), (5...120).contains(delay) else { throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .seconds(delay))
        }
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .utility))
            source.setEventHandler { work.stop(); startDelay.cancel() }
            source.resume()
            return source
        }
        @Sendable func finish(_ status: String, code: Int32? = nil, detail: String) {
            for source in signals { source.cancel(); source.setEventHandler(handler: nil) }
            do {
                var audit = originalAudit
                audit["pid"] = .int(Int64(getpid()))
                audit["status"] = .string(status)
                audit["exitCode"] = code.map { .int(Int64($0)) }
                audit["detail"] = .string(detail)
                audit["completedAt"] = .string(NativeTimestampFormat.plainZulu(Date()))
                try JSONEncoder().encode(audit).write(to: auditURL, options: .atomic)
            } catch {
                FileHandle.standardError.write(Data("Installer settlement failed: \(error)\n".utf8))
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await startDelay.value
            } onCancel: {
                work.stop()
                startDelay.cancel()
            }
            let log = URL(fileURLWithPath: args[4])
            try Data().write(to: log, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: log)
            let exitedBeforeLaunchRequest: Int32 = 78
            let installerCommand = #"""
                set -e
                trap 'exit \#(exitedBeforeLaunchRequest)' EXIT
                source "$0" "$@"
                """#
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", installerCommand, args[3], "--launch-receipt=" + args[7]]
            process.currentDirectoryURL = URL(fileURLWithPath: args[2])
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            await work.run(reapDescendantsOnExit: false) { exit in
                try? output.close()
                let detail = exit.terminationError ?? exit.launchError ?? (exit.stopped
                    ? "Installation stopped. Installer output is saved in log_path; any completed installation steps remain."
                    : "Installer exited; its output is saved in log_path.")
                finish(exit.stopped ? "stopped" : exit.code == 0 ? "completed" : "failed", code: exit.code,
                    detail: detail)
                if !exit.launched || exit.code == exitedBeforeLaunchRequest {
                    await receipt.endHandoff(stopped: exit.stopped, beforeLaunch: true, effects: exit.launched ? .unknown : .none,
                        detail: "The installer ended before requesting the replacement launch. " + detail)
                } else if exit.stopped {
                    await receipt.endHandoff(stopped: true, beforeLaunch: false, effects: .unknown,
                        detail: "The installer was stopped. A replacement launch may already have been requested.")
                } else if exit.code != 0 {
                    await receipt.endHandoff(stopped: false, beforeLaunch: false, effects: .unknown,
                        detail: "The installer failed without proving whether the replacement launched. " + detail)
                }
            }
        } catch {
            let stopped = error is CancellationError
            await settle {
                finish(stopped ? "stopped" : "failed", detail: String(describing: error))
                await receipt.endHandoff(stopped: stopped, beforeLaunch: true, effects: .none,
                    detail: stopped ? "Stop ended the handoff before the installer started."
                        : "The installer could not start: " + error.localizedDescription)
            }
        }
        return true
    }
}
