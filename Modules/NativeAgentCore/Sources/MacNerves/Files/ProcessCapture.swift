import Foundation
import Dispatch
import NativeAgentCore
// Blueprint: | `ProcessCapture.swift` | `runProcess`: `ManagedProcess` lifetime/group settlement; strict UTF-8 or caller-owned bytes |

package struct FileSystemProcessRunResult: Sendable {
    package var launched: Bool
    package var timedOut: Bool
    var termination: ManagedProcess.Termination? = nil
    package var status: Int32 { termination?.status ?? -1 }
    package var stdout: String
    var stderr: String
    var stdoutTruncated: Bool = false
    var stderrTruncated: Bool = false
    package var captureReadFailed: Bool = false
    var rawOutput: (stdout: Data, stderr: Data)? = nil
}

package func runProcess(
    _ launchPath: String, _ args: [String], cwd: URL? = nil,
    timeout: TimeInterval?, environment: [String: String]? = nil, captureByteLimit: Int? = nil,
    captureAsBytes: Bool = false, life: TurnDeadline? = nil
) -> FileSystemProcessRunResult {
    let process = ManagedProcess()
    process.life = life
    process.currentDirectoryURL = cwd
    return captureProcessOutput(process, launchPath, args, timeout: timeout,
        environment: environment, captureByteLimit: captureByteLimit, captureAsBytes: captureAsBytes)
}

func runProcess(
    _ launchPath: String, _ args: [String], cwdDescriptor: Int32,
    inheritDescriptor: (source: Int32, target: Int32)? = nil,
    deadline: TimeInterval, environment: [String: String]? = nil, captureByteLimit: Int? = nil, captureAsBytes: Bool = false
) async -> FileSystemProcessRunResult {
    let process = ManagedProcess()
    process.currentDirectoryDescriptor = cwdDescriptor
    process.inheritedDescriptor = inheritDescriptor
    let launch = ProcessExecution.Launch(process)
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: captureProcessOutput(process, launchPath, args, timeout: nil,
                    environment: environment, captureByteLimit: captureByteLimit, captureAsBytes: captureAsBytes,
                    launch: launch, deadline: deadline))
            }
        }
    } onCancel: { launch.cancel() }
}

private func captureProcessOutput(
    _ process: ManagedProcess, _ launchPath: String, _ args: [String],
    timeout: TimeInterval?, environment: [String: String]?, captureByteLimit: Int?, captureAsBytes: Bool,
    launch: ProcessExecution.Launch? = nil, deadline: TimeInterval? = nil
) -> FileSystemProcessRunResult {
    let outPipe = Pipe(), errPipe = Pipe()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = args
    process.environment = environment
    process.standardOutput = outPipe
    process.standardError = errPipe
    let capturedOut: ProcessExecution.Output, capturedErr: ProcessExecution.Output
    do {
        capturedOut = try ProcessExecution.Output(outPipe, limit: captureByteLimit)
        do { capturedErr = try ProcessExecution.Output(errPipe, limit: captureByteLimit) }
        catch { capturedOut.drain.stopAndWait(); throw error }
    } catch {
        return FileSystemProcessRunResult(launched: false, timedOut: false,
            stdout: "", stderr: "Process capture could not start: \(error.localizedDescription)", captureReadFailed: true)
    }
    let remaining = deadline.map { $0 - ProcessInfo.processInfo.systemUptime } ?? timeout
    if let remaining, remaining <= 0, deadline != nil {
        capturedOut.drain.stopAndWait()
        capturedErr.drain.stopAndWait()
        return .init(launched: false, timedOut: true, stdout: "", stderr: "Search deadline reached.")
    }
    do {
        if let launch { try launch.start(timeout: remaining) }
        else { try process.run(timeout: remaining) }
    } catch {
        capturedOut.drain.stopAndWait()
        capturedErr.drain.stopAndWait()
        return FileSystemProcessRunResult(launched: false, timedOut: false,
            stdout: "", stderr: "Process launch failed: \(error.localizedDescription)")
    }
    process.waitForSettlement()
    launch?.settled()
    capturedOut.drain.stop()
    capturedErr.drain.stop()
    capturedOut.drain.waitForEOF()
    capturedErr.drain.waitForEOF()
    let out = capturedOut.bytes, err = capturedErr.bytes
    let stdout = captureAsBytes ? nil : String(data: out.data, encoding: .utf8)
    let stderr = captureAsBytes ? nil : String(data: err.data, encoding: .utf8)
    let incomplete = capturedOut.drain.captureIncomplete || capturedErr.drain.captureIncomplete
    let invalidText = !captureAsBytes && (stdout == nil || stderr == nil)
    var problems: [String] = []
    if let failure = process.terminationError { problems.append(failure) }
    if incomplete {
        problems.append("Process output could not be read completely.")
    }
    if invalidText { problems.append("Process output is not valid UTF-8.") }
    return FileSystemProcessRunResult(launched: true, timedOut: process.timedOut,
        termination: process.termination, stdout: stdout ?? "",
        stderr: ([stderr].compactMap { $0 } + problems).joined(separator: "\n"),
        stdoutTruncated: out.truncated, stderrTruncated: err.truncated,
        captureReadFailed: !problems.isEmpty,
        rawOutput: captureAsBytes || (incomplete && invalidText) ? (out.data, err.data) : nil)
}
