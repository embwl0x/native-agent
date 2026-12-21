import Darwin
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentLineProcess.swift` | `AgentLineProcess`: one approved program speaking line-delimited or whole-document JSON over stdio, in its own process group |

package actor AgentLineProcess {
    package enum Failure: Error, LocalizedError {
        case tooLarge
        case unreadable(String)
        case pipeSetupAfterLaunch(cause: any Error, terminationUnconfirmed: String?)

        package var errorDescription: String? {
            switch self {
            case .tooLarge: "The program wrote a line over 16 MiB; its output was not read further."
            case .unreadable(let detail): "The program wrote a line that is not JSON: \(detail)"
            case .pipeSetupAfterLaunch(let cause, let terminationUnconfirmed):
                "The program launched, but its pipes could not be set up: \(cause.localizedDescription). "
                    + (terminationUnconfirmed ?? "Its process group was terminated.")
            }
        }
    }

    static let lineLimit = 16 * 1_048_576

    package nonisolated let lines: AsyncThrowingStream<JSONValue, Error>
    private let writer: AgentACPPipeWriter
    private let reader: AgentACPPipeReader
    private let parser: Task<Void, Never>
    private let pid: pid_t
    private let tree: ProcessTreeSnapshot
    private var stopping: Task<String?, Never>?

    package init(executable: String, arguments: [String], directory: URL, environment: [String: String],
                 approved: AgentACPExecutable, singleJSON: Bool = false) async throws {
        let input = Pipe(), output = Pipe()
        let pid = try AgentACPProcess.spawn(executable: executable, arguments: arguments, directory: directory,
            environment: environment, input: input, output: output, approvedExecutable: approved)
        let tree = ProcessTreeReaper.snapshot(rootPID: pid)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let reader: AgentACPPipeReader
        let writer: AgentACPPipeWriter
        var openedReader: AgentACPPipeReader? = nil
        do {
            reader = try AgentACPPipeReader(handle: output.fileHandleForReading)
            openedReader = reader
            writer = try AgentACPPipeWriter(handle: input.fileHandleForWriting) { reader.cancel(throwing: AgentACPClient.Failure.interrupted) }
        }
        catch {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            let terminationUnconfirmed = await settle { [openedReader] in
                if let openedReader {
                    openedReader.cancel()
                    await openedReader.closed.park()
                }
                return await AgentACPProcess.finish(pid, snapshot: tree)
            }
            throw Failure.pipeSetupAfterLaunch(cause: error, terminationUnconfirmed: terminationUnconfirmed)
        }
        try? output.fileHandleForReading.close()
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(bufferingPolicy: .unbounded)
        self.reader = reader
        self.writer = writer
        self.pid = pid
        self.tree = tree
        lines = pair.stream
        let continuation = pair.continuation
        let parser = Task.detached {
            defer {
                reader.cancel()
                if !Task.isCancelled { writer.close() }
            }
            var line = Data()
            do {
                for try await chunk in reader.chunks {
                    try Task.checkCancellation()
                    reader.consumed()
                    if singleJSON {
                        line.append(chunk)
                        guard line.count <= Self.lineLimit else { throw Failure.tooLarge }
                        continue
                    }
                    var rest = chunk[...]
                    while let end = rest.firstIndex(of: 10) {
                        line.append(contentsOf: rest[..<end])
                        guard line.count <= Self.lineLimit else { throw Failure.tooLarge }
                        if let value = try Self.parse(line) { continuation.yield(value) }
                        line.removeAll(keepingCapacity: true)
                        rest = rest[rest.index(after: end)...]
                    }
                    line.append(contentsOf: rest)
                    guard line.count <= Self.lineLimit else { throw Failure.tooLarge }
                }
                try Task.checkCancellation()
                if let value = try Self.parse(line) { continuation.yield(value) }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        self.parser = parser
        continuation.onTermination = { termination in
            if case .cancelled = termination { parser.cancel(); reader.cancel() }
        }
    }

    private static func parse(_ line: Data) throws -> JSONValue? {
        guard line.contains(where: { ![9, 10, 13, 32].contains($0) }) else { return nil }
        do { return try JSONValue.parse(line) }
        catch { throw Failure.unreadable(String(decoding: line.prefix(200), as: UTF8.self)) }
    }

    package func send(_ value: JSONValue) async throws {
        try await writer.send(AgentACPPipeWriter.frame(value))
    }

    package func interrupt(_ value: JSONValue) async throws {
        let frame = try AgentACPPipeWriter.frame(value)
        try await settle { [writer] in try writer.interrupt([(frame, nil)]) }
    }

    package func closeInput() {
        writer.close()
    }

    package nonisolated func failOutput(_ error: any Error) { reader.cancel(throwing: error) }

    @discardableResult
    package func stop(grace: Duration = .milliseconds(200)) async -> String? {
        if let stopping { return await stopping.value }
        closeInput()
        parser.cancel()
        reader.cancel()
        let stopping = Task.detached { [pid, tree, parser, reader, writer] in
            await parser.value
            await reader.closed.park()
            await writer.closed.park()
            return await AgentACPProcess.finish(pid, snapshot: tree, grace: grace)
        }
        self.stopping = stopping
        return await stopping.value
    }
}
