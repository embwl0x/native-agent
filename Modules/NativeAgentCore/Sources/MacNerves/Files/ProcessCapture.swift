import Foundation
import Synchronization
import NativeAgentCore
// Blueprint: | `ProcessCapture.swift` | `runProcess`: `ManagedProcess` lifetime/group settlement; strict UTF-8 or caller-owned bytes |

package struct FileSystemProcessRunResult {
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
    timeout: TimeInterval, environment: [String: String]? = nil, captureByteLimit: Int? = nil,
    captureAsBytes: Bool = false
) -> FileSystemProcessRunResult {
    let process = ManagedProcess()
    process.currentDirectoryDescriptor = cwdDescriptor
    process.inheritedDescriptor = inheritDescriptor
    return captureProcessOutput(process, launchPath, args, timeout: timeout,
        environment: environment, captureByteLimit: captureByteLimit, captureAsBytes: captureAsBytes)
}

private func captureProcessOutput(
    _ process: ManagedProcess, _ launchPath: String, _ args: [String],
    timeout: TimeInterval?, environment: [String: String]?, captureByteLimit: Int?, captureAsBytes: Bool
) -> FileSystemProcessRunResult {
    let outPipe = Pipe(), errPipe = Pipe()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = args
    process.environment = environment
    process.standardOutput = outPipe
    process.standardError = errPipe
    let capturedOut = Mutex(ProcessPipeCapture()), capturedErr = Mutex(ProcessPipeCapture())
    let outDrain: ProcessPipeDrain
    let errDrain: ProcessPipeDrain
    do {
        outDrain = try ProcessPipeDrain(handle: outPipe.fileHandleForReading) { chunk in
            capturedOut.withLock { $0.append(chunk, byteLimit: captureByteLimit) }
        }
        do {
            errDrain = try ProcessPipeDrain(handle: errPipe.fileHandleForReading) { chunk in
                capturedErr.withLock { $0.append(chunk, byteLimit: captureByteLimit) }
            }
        } catch { outDrain.stopAndWait(); throw error }
    } catch {
        return FileSystemProcessRunResult(launched: false, timedOut: false,
            stdout: "", stderr: "Process capture could not start: \(error.localizedDescription)", captureReadFailed: true)
    }
    do { try process.run(timeout: timeout) }
    catch {
        outDrain.stopAndWait()
        errDrain.stopAndWait()
        return FileSystemProcessRunResult(launched: false, timedOut: false,
            stdout: "", stderr: "Process launch failed: \(error.localizedDescription)")
    }
    process.waitForSettlement()
    outDrain.stop()
    errDrain.stop()
    outDrain.waitForEOF()
    errDrain.waitForEOF()
    let out = capturedOut.withLock { $0 }, err = capturedErr.withLock { $0 }
    let stdout = captureAsBytes ? nil : String(data: out.data, encoding: .utf8)
    let stderr = captureAsBytes ? nil : String(data: err.data, encoding: .utf8)
    let incomplete = outDrain.captureIncomplete || errDrain.captureIncomplete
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

private struct ProcessPipeCapture {
    var data = Data()
    var truncated = false
    mutating func append(_ chunk: Data, byteLimit: Int?) {
        let retained = min(chunk.count, max(0, (byteLimit ?? Int.max) - data.count))
        data.append(chunk.prefix(retained))
        if retained < chunk.count { truncated = true }
    }
}
