import Foundation
import Darwin
import Synchronization
@unsafe @preconcurrency import Dispatch
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `LLMClient+CodexAdapter.swift` | `CodexProcess`: one process lifecycle; strict UTF-8 pipes |

final class CodexUTF8Output: Sendable {
    struct Snapshot: Sendable {
        let text: String
        let undecodable: Data
    }
    private let state = Mutex((pending: [UInt8](), text: "", invalid: false))

    func append(_ data: Data) -> String? {
        state.withLock { state in
            state.pending.append(contentsOf: data)
            guard !state.invalid else { return nil }
            var cursor = 0
            while cursor < state.pending.count {
                let first = state.pending[cursor]
                let width: Int
                switch first {
                case 0...0x7F: width = 1
                case 0xC2...0xDF: width = 2
                case 0xE0...0xEF: width = 3
                case 0xF0...0xF4: width = 4
                default: state.invalid = true; width = 0
                }
                guard !state.invalid else { break }
                for offset in 1..<width {
                    guard cursor + offset < state.pending.count else { break }
                    let byte = state.pending[cursor + offset]
                    let range: ClosedRange<UInt8>
                    if offset == 1, first == 0xE0 { range = 0xA0...0xBF }
                    else if offset == 1, first == 0xED { range = 0x80...0x9F }
                    else if offset == 1, first == 0xF0 { range = 0x90...0xBF }
                    else if offset == 1, first == 0xF4 { range = 0x80...0x8F }
                    else { range = 0x80...0xBF }
                    if !range.contains(byte) { state.invalid = true; break }
                }
                guard !state.invalid, cursor + width <= state.pending.count else { break }
                cursor += width
            }
            guard cursor > 0 else { return nil }
            let delta = String(decoding: state.pending.prefix(cursor), as: UTF8.self)
            state.pending.removeFirst(cursor)
            state.text += delta
            return delta
        }
    }

    func finish() -> Snapshot {
        state.withLock { state in Snapshot(text: state.text, undecodable: Data(state.pending)) }
    }
}

struct CodexOutputEncodingFailure: Error, Sendable, LocalizedError, ProviderFailureWrapping {
    let stdout: CodexUTF8Output.Snapshot
    let stderr: CodexUTF8Output.Snapshot
    var providerFailureCause: Error { ProviderFailure.Diagnostic(cause: .malformedResponse, detail: detail) }
    var providerWorkState: ProviderFailure.WorkState? { .outcomeUnknown }
    var errorDescription: String? { detail }
    private var detail: String {
        """
            Codex output was not valid UTF-8: stdout retained \(stdout.text.utf8.count) valid bytes and \(stdout.undecodable.count) undecodable bytes; \
            stderr retained \(stderr.text.utf8.count) valid bytes and \(stderr.undecodable.count) undecodable bytes. The reply is incomplete; inspect the \
            Codex output encoding before another call.
            """
    }
}

private final class CodexProcessInput: Sendable {
    private struct State {
        var channel: DispatchIO?
        var cancelled = false
        var failure: String?
    }
    private let state = Mutex(State())
    private let finished = DispatchGroup()

    init(handle: FileHandle, data: Data, onFailure: @escaping @Sendable () -> Void) throws {
        let descriptor = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0 else {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            Darwin.close(descriptor)
            throw error
        }
        do { try handle.close() }
        catch { Darwin.close(descriptor); throw error }
        let queue = DispatchQueue(label: "NativeAgent.codex.stdin")
        finished.enter()
        let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { [self] error in
            let closed = Darwin.close(descriptor)
            let closeError = errno
            state.withLock {
                if error != 0, !$0.cancelled {
                    $0.failure = "Codex stdin cleanup failed: \(NSError(domain: NSPOSIXErrorDomain, code: Int(error)).localizedDescription)"
                }
                if closed != 0 {
                    $0.failure = "Codex stdin close failed: \(NSError(domain: NSPOSIXErrorDomain, code: Int(closeError)).localizedDescription)"
                }
                $0.channel = nil
            }
            finished.leave()
        }
        state.withLock { $0.channel = channel }
        let bytes = unsafe data.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: queue) { [self] done, _, error in
            if error != 0 {
                let failed = state.withLock {
                    guard !$0.cancelled else { return false }
                    $0.failure = "Could not deliver Codex stdin: \(NSError(domain: NSPOSIXErrorDomain, code: Int(error)).localizedDescription)"
                    return true
                }
                if failed { onFailure() }
            }
            if done { channel.close() }
        }
    }

    var captureFailure: String? { state.withLock { $0.failure } }
    func wait() { finished.wait() }
    func stop() {
        let channel = state.withLock { $0.cancelled = true; return $0.channel }
        channel?.close(flags: .stop)
    }
}

private struct CodexProcessInvocation: Sendable {
    let executable: String
    let arguments: [String]
    let stdin: String
    let environment: [String: String]
    let call: LLMCall
    let images: [(fileExtension: String, data: Data)]
    var measuresUsage: Bool { !call.preview && call.turn?.tokenBudget != nil }

    fileprivate func run(
        stdout: @escaping @Sendable (Data) -> Void,
        stdoutClosed: @escaping @Sendable (ProcessPipeDrain.End) -> Void,
        stderr: @escaping @Sendable (Data) -> Void,
        exited: @escaping @Sendable (Int32, String?) -> Void
    ) throws {
        let proc = ManagedProcess()
        proc.life = call.turn?.enclosingCall
        var environment = self.environment
        environment["PATH"] = CodexExecutable.augmentedPath(environment["PATH"])
        proc.executableURL = try CodexExecutable.resolveCodexExecutable(
            environment: environment, program: executable)
        let imageDirectory: URL?
        if images.isEmpty {
            imageDirectory = nil
        } else {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("nativeagent-codex-images-\(UUID().uuidString)", isDirectory: true)
            guard !directory.path.contains(",") else {
                throw LLMError.providerError(message: "Codex CLI cannot attach images from a temporary path containing a comma.")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            imageDirectory = directory
        }
        var launched = false
        defer {
            if !launched, let failure = Self.removeImageDirectory(imageDirectory) {
                TurnTraceBus.fireFromContext(kind: "codex.attachment.cleanupFailed", surface: call.surface,
                    payload: .object(["cause": .string(failure)]), turn: call.turn)
            }
        }
        var childArguments = arguments
        if let imageDirectory {
            for (index, image) in images.enumerated() {
                let file = imageDirectory.appendingPathComponent("image-\(index + 1).\(image.fileExtension)")
                try image.data.write(to: file, options: .withoutOverwriting)
                childArguments += ["--image", file.path]
            }
            childArguments += ["--ephemeral", "--", "-"]
            try Task.checkCancellation()
        }
        proc.arguments = childArguments
        proc.environment = environment
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = inPipe
        let stdoutReader: ProcessPipeDrain
        let stderrReader: ProcessPipeDrain
        do {
            stdoutReader = try ProcessPipeDrain(handle: outPipe.fileHandleForReading, onData: stdout, onEnd: stdoutClosed)
            do {
                stderrReader = try ProcessPipeDrain(handle: errPipe.fileHandleForReading, onData: stderr)
            } catch {
                stdoutReader.stopAndWait()
                throw error
            }
        } catch {
            for pipe in [outPipe, errPipe, inPipe] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            throw error
        }
        let input: CodexProcessInput
        do {
            input = try CodexProcessInput(handle: inPipe.fileHandleForWriting, data: Data(stdin.utf8)) {
                if proc.isRunning { ProcessTreeReaper.quiesceAndKill(proc.groupSnapshot) }
            }
        } catch {
            stdoutReader.stopAndWait()
            stderrReader.stopAndWait()
            throw error
        }
        let processEnd = AsyncStream<Void>.makeStream()
        proc.terminationHandler = { p in
            defer { processEnd.continuation.finish() }
            if p.terminationError != nil {
                input.stop()
                stdoutReader.stop()
                stderrReader.stop()
            }
            input.wait()
            stdoutReader.waitForEOF()
            stderrReader.waitForEOF()
            let failures = [p.terminationError, input.captureFailure, stdoutReader.captureFailure,
                            stderrReader.captureFailure, Self.removeImageDirectory(imageDirectory)].compactMap { $0 }
            let failure = failures.isEmpty ? nil : failures.joined(separator: "; ")
            exited(p.terminationStatus, failure)
        }
        do {
            try proc.run()
            launched = true
            if measuresUsage { call.lifetime.sending?() }
            call.lifetime.transportDispatched?()
        } catch {
            input.stop()
            input.wait()
            stdoutReader.stopAndWait()
            stderrReader.stopAndWait()
            for pipe in [outPipe, errPipe, inPipe] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            throw error
        }
        if measuresUsage, let work = call.replyWork {
            let drain = Task {
                var iterator = processEnd.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            let group = proc.groupSnapshot
            work.own(drain, stop: { ProcessTreeReaper.quiesceAndKill(group) })
        }
        if input.captureFailure != nil, proc.isRunning { ProcessTreeReaper.quiesceAndKill(proc.groupSnapshot) }
    }

    private static func removeImageDirectory(_ directory: URL?) -> String? {
        guard let directory else { return nil }
        do {
            try FileManager.default.removeItem(at: directory)
            return nil
        } catch {
            return "Codex image attachment cleanup failed: \(error.localizedDescription)"
        }
    }
}

private struct CodexUsageEvents {
    private var pending = ""
    private var hasReply = false
    private var completed = false

    mutating func consume(_ chunk: String, reply: (String) -> Void) throws {
        pending += chunk
        let lines = pending.components(separatedBy: "\n")
        pending = lines.last ?? ""
        for line in lines.dropLast() where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = event["type"] as? String else { throw LLMError.failure(.malformedResponse) }
            switch type {
            case "turn.completed":
                completed = true
                guard let usage = event["usage"] as? [String: Any] else { continue }
                LLMCallTraceRecorder.captureUsage(LLMUsage(inputTokens: LLMUsage.intValue(usage["input_tokens"]),
                    outputTokens: LLMUsage.intValue(usage["output_tokens"]),
                    cacheReadInputTokens: LLMUsage.intValue(usage["cached_input_tokens"]),
                    cacheWriteInputTokens: LLMUsage.intValue(usage["cache_write_input_tokens"])))
            case "item.completed":
                guard let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
                      let text = item["text"] as? String, !text.isEmpty else { continue }
                reply(hasReply ? "\n\n" + text : text)
                hasReply = true
            default: break
            }
        }
    }

    mutating func finish(reply: (String) -> Void) throws {
        try consume("\n", reply: reply)
        guard completed else { throw LLMError.streamTruncated(message: "Codex exited without reporting a completed turn.") }
    }
}

public final class CodexProcess: LLMTransport {
    public var requiresNetworkPath: Bool { true }
    public static let toolWire = ProviderToolWire.textMarkers
    public static let carriesImages = true
    public func openConnection() async {}
    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int { 0 }

    public let providerId: String = "codex"
    private let processEnvironment = ProcessInfo.processInfo.environment
    private let dataRootOverride: URL?

    public init(dataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
    }

    private func resolvedAuthPath() -> URL {
        ChatGPTTransport.preferredAuthPath(
            dataRoot: dataRootOverride,
            environment: processEnvironment
        )
    }

    private func childEnvironment(authPath: URL) -> [String: String] {
        var environment = ManagedProcess.agentEnvironment(processEnvironment)
        environment["CODEX_HOME"] = ChatGPTTransport.codexHomeForChild(authPath: authPath).path
        if let dataRootOverride { environment["NATIVE_AGENT_DATA_ROOT"] = dataRootOverride.path }
        return environment
    }

    private static func prepareCodexHome(_ authPath: URL) async throws -> String? {
        try await ChatGPTTransport.prepareCodexChildHome(
            ChatGPTTransport.codexHomeForChild(authPath: authPath), authPath: authPath
        )
    }

    static func classifyCodexFailure(exitCode: Int32, stdout: String, stderr: String) -> Error {
        let diagnostic = stderr.isEmpty ? stdout : stderr
        let detail = boundedCodexTail(diagnostic)
        func textFailure() -> LLMError {
            classifyCodexTextFailure(exitCode: exitCode, hay: (stderr + "\n" + stdout).lowercased(), detail: detail)
        }
        let status = codexErrorStatus(stderr)
        let reason = ProviderFailure.Reason.reported(provider: "codex", status: status, error: nil, detail: diagnostic)
        if let status {
            let cause = ProviderFailure.codexHTTPFailure(status: status, textFailure: textFailure())
            return ProviderFailure.Diagnostic(cause: cause.explained(by: reason), detail: "Codex HTTP \(status): \(detail)")
        }
        let failure = textFailure()
        guard let reason, let cause = ProviderFailure.classify(failure) else { return failure }
        let refusal = cause == .malformedResponse ? ProviderFailure.requestRejected(reason: reason) : cause.explained(by: reason)
        return ProviderFailure.Diagnostic(cause: refusal, detail: detail)
    }

    private static func codexErrorStatus(_ stderr: String) -> Int? {
        let pattern = #"(?im)^[ \t]*(?:error:[ \t]*)?(?:unexpected[ \t]+)?status[: \t]+([45][0-9]{2})\b"#
        let range = NSRange(stderr.startIndex..<stderr.endIndex, in: stderr)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: stderr, range: range),
              let code = Range(match.range(at: 1), in: stderr) else { return nil }
        return Int(stderr[code])
    }

    private static func classifyCodexTextFailure(exitCode: Int32, hay: String, detail: String) -> LLMError {
        if let status = ProviderFailure.httpStatusCode(inDescription: hay) {
            if status == 401 || status == 403 {
                return .authRejected(provider: "codex", detail: detail.isEmpty ? nil : detail)
            }
            if ProviderFailure.isRecoverableStatus(status) {
                return .transient(
                    message: "codex: \(detail.isEmpty ? "HTTP \(status)" : detail)")
            }
        }
        let authSignatures = [
            "not logged in", "please log in", "log in with", "login required",
            "please run codex login", "codex login", "unauthorized",
            "authentication", "auth error", "token expired", "expired token",
            "invalid api key", "invalid token", "no api key", "missing api key",
            "re-authenticate", "reauthenticate", "sign in", "forbidden",
        ]
        if authSignatures.contains(where: { containsWholePhrase($0, in: hay) }) {
            return .authRejected(provider: "codex", detail: detail.isEmpty ? nil : detail)
        }
        let rateSignatures = ProviderFailure.ratePhrases + ["overloaded", "temporarily unavailable", "try again later"]
        if rateSignatures.contains(where: { containsWholePhrase($0, in: hay) }) {
            return .transient(message: "codex: \(detail.isEmpty ? "rate limited" : detail)")
        }
        return .underlying(message: detail.isEmpty ? "codex exited \(exitCode)" : detail)
    }

    static func containsWholePhrase(_ phrase: String, in haystack: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        guard let regex = try? NSRegularExpression(
            pattern: "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
        ) else {
            return haystack.contains(phrase)
        }
        let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
        return regex.firstMatch(in: haystack, range: range) != nil
    }

    static func boundedCodexTail(_ s: String, max: Int = 600) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count <= max { return t }
        return "…" + String(t.suffix(max))
    }

    private func stream(
        prompt: String,
        system: String?,
        model: String, call: LLMCall,
        images: [(fileExtension: String, data: Data)]
    ) -> AsyncThrowingStream<String, Error> {
        guard !Task.isCancelled, call.replyWork?.isStopped != true else {
            return AsyncThrowingStream { $0.finish(throwing: CancellationError()) }
        }
        let authPath = resolvedAuthPath()
        let work = call.replyWork ?? ProviderReplyWork()
        return AsyncThrowingStream { continuation in
            let task = Task {
                var sawContent = false
                var output = ""
                do {
                    try Task.checkCancellation()
                    if work.isStopped { throw CancellationError() }
                    let args = try arguments(model: model, authPath: authPath, call: call)
                    let invocation = CodexProcessInvocation(
                        executable: try CodexExecutable.resolveCodexExecutable(environment: processEnvironment).path,
                        arguments: args,
                        stdin: Self.composedPrompt(system: system, prompt: prompt),
                        environment: childEnvironment(authPath: authPath), call: call, images: images
                    )
                    if let handed = try await Self.prepareCodexHome(authPath), !handed.isEmpty { call.sentCredential?.sending(token: handed) }
                    if work.isStopped { throw CancellationError() }
                    let upstream = Self.defaultStreamingRunner(invocation)
                    func keep(_ chunk: String) {
                        output += chunk
                        if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            sawContent = true
                        }
                        continuation.yield(chunk)
                    }
                    var usageEvents = CodexUsageEvents()
                    for try await chunk in upstream {
                        if invocation.measuresUsage { try usageEvents.consume(chunk, reply: keep) }
                        else { keep(chunk) }
                    }
                    if invocation.measuresUsage { try usageEvents.finish(reply: keep) }
                    guard sawContent || call.allowsSilentCompletion else {
                        throw ProviderFailure.Diagnostic(cause: .emptyCompletion,
                            detail: "codex closed stdout without reply text")
                    }
                    await retainProducedReply(output, error: nil, call: call)
                    continuation.finish()
                } catch is CancellationError {
                    await retainProducedReply(output, error: CancellationError(), call: call)
                    continuation.finish(throwing: CancellationError())
                } catch let err as any ProviderFailureWrapping {
                    await retainProducedReply(output, error: err, call: call)
                    continuation.finish(throwing: err)
                } catch let err as LLMError {
                    await retainProducedReply(output, error: err, call: call)
                    continuation.finish(throwing: err)
                } catch {
                    await retainProducedReply(output, error: error, call: call)
                    continuation.finish(throwing: LLMError.underlying(message: "codex: \(error)"))
                }
            }
            work.own(task, stop: {})
            continuation.onTermination = { ending in
                if case .cancelled = ending { work.stop() }
            }
        }
    }

    @concurrent nonisolated private func retainProducedReply(_ output: String, error: Error?, call: LLMCall) async {
        guard !call.preview else { return }
        var payload: [String: JSONValue] = [
            "outputPreview": .string(String(TurnTraceRedactor.redactText(output).prefix(2_000))),
            "outputBytes": .int(Int64(output.utf8.count)),
        ]
        if let error { payload["error"] = .string(ProviderFailure.diagnosticDescription(error)) }
        var retentionFailed = false
        if !output.isEmpty {
            switch ProviderOutputDiagnostics.writeDiagnostic(output, reason: "Codex output at stdout settlement", dataRoot: dataRootOverride, call: call) {
            case .success(let path):
                if let path { payload["outputPath"] = .string(path.path) }
                else { retentionFailed = true; payload["retentionError"] = .string("Codex output retention returned no path.") }
            case .failure(let cause):
                retentionFailed = true
                payload["retentionError"] = .string(ProviderFailure.diagnosticDescription(cause))
            }
        }
        let row = TurnTraceEvent(kind: "codex.reply.produced", title: "Codex produced reply",
            status: error == nil && !retentionFailed ? "ok" : "failed",
            payload: .object(payload), createdAt: NativeTimestampFormat.plainZulu(Date()),
            turnId: call.turn?.id, sessionId: call.session, surface: call.surface, turn: call.turn)
        let root = call.traceDataRoot ?? dataRootOverride
        await settle { await TurnTracePersistLane(dataRootOverride: root).append(row) }
    }

    public func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema]?, call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        let source = ReplyStream { continuation in
            let task = Task {
                do {
                    guard tools?.isEmpty != false else {
                        throw LLMError.providerError(message: "Codex CLI receives tools through NativeAgent text markers.")
                    }
                    let prompt = llmCompatibilityPrompt(messages: messages, attachingImages: true) { role in
                        role == .user ? "USER:" : "ASSISTANT:"
                    }
                    var images: [(fileExtension: String, data: Data)] = []
                    for block in messages.flatMap(\.content) {
                        guard case .image(let mediaType, let base64, _, _) = block else { continue }
                        let fileExtension = switch mediaType {
                        case "image/png": "png"
                        case "image/jpeg": "jpg"
                        case "image/gif": "gif"
                        case "image/webp": "webp"
                        default: ""
                        }
                        guard !fileExtension.isEmpty else {
                            throw LLMError.providerError(message: "Codex CLI cannot attach image #\(images.count + 1) in its current format.")
                        }
                        guard let data = Data(base64Encoded: base64), !data.isEmpty else {
                            throw LLMError.providerError(message: "Codex CLI image #\(images.count + 1) has invalid attachment data.")
                        }
                        images.append((fileExtension, data))
                    }
                    try Task.checkCancellation()
                    for try await chunk in stream(prompt: prompt.text, system: system, model: model, call: call, images: images) {
                        try Task.checkCancellation()
                        continuation.yield(.textDelta(chunk))
                    }
                    try Task.checkCancellation()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: ProviderFailure.normalize(error))
                }
            }
            call.replyWork?.own(task, stop: {})
            continuation.onTermination = { ending in
                if case .cancelled = ending { task.cancel() }
            }
        }
        guard system?.contains(AnthropicOAuthTransport.textToolProtocolHeader) == true else { return source }
        return AnthropicOAuthTransport.endingCallBlock(source, call: call)
    }

    private func arguments(model: String, authPath: URL, call: LLMCall) throws -> [String] {
        var args: [String] = [
            "exec", "--color", "never", "--skip-git-repo-check",
            "--ignore-user-config", "--ignore-rules", "--strict-config",
            "--sandbox", "read-only", "--enable", "skip_host_skill_discovery",
            "-c", "web_search=\"disabled\"", "-c", "tools.update_plan.enabled=false",
        ]
        if !call.preview, call.turn?.tokenBudget != nil { args.append("--json") }
        for feature in [
            "shell_tool", "unified_exec", "multi_agent", "apps", "plugins", "hooks",
            "view_image", "image_generation", "in_app_browser", "computer_use",
            "in_app_local_automation", "skill_search", "skill_mcp_dependency_install",
            "tool_suggest", "request_permissions_tool", "enable_mcp_apps",
            "multi_agent_v2", "goals", "sleep_tool",
        ] {
            args.append(contentsOf: ["--disable", feature])
        }
        if let effort = try OpenAIExecutionControls.reasoningEffort(
            model: model,
            requested: call.admission?.reasoningEffort,
            transport: .codexCLI,
            dataRoot: dataRootOverride ?? PersistenceCore.defaultDataRoot(),
            oauthAuthURL: authPath, preview: call.preview
        ) {
            args.append(contentsOf: ["-c", "model_reasoning_effort=\"\(effort)\""])
        }
        if let tier = try OpenAIExecutionControls.serviceTier(
            model: model,
            requested: call.admission?.serviceTier,
            transport: .codexCLI,
            dataRoot: dataRootOverride ?? PersistenceCore.defaultDataRoot(),
            oauthAuthURL: authPath, preview: call.preview
        ) {
            args.append(contentsOf: ["-c", "service_tier=\"\(tier)\""])
        }
        args.append(contentsOf: ["-m", model])
        return args
    }

    static func composedPrompt(system: String?, prompt: String) -> String {
        guard let system,
              !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return prompt }
        return system + "\n\n" + prompt
    }

    private static func defaultStreamingRunner(_ inv: CodexProcessInvocation) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let activity = inv.call.lifetime.activity
            let admitted = inv.call.lifetime.admitted
            let stdout = CodexUTF8Output(), stderr = CodexUTF8Output()
            do {
                try inv.run(stdout: { data in
                    if !data.isEmpty { activity?(); admitted?() }
                    if let text = stdout.append(data) { continuation.yield(text) }
                }, stdoutClosed: { ending in
                    let out = stdout.finish()
                    switch ending {
                    case .stopped: break
                    case .failed(let detail):
                        continuation.finish(throwing: LLMError.underlying(message: "Codex stdout capture failed: \(detail)"))
                    case .eof:
                        if !out.undecodable.isEmpty {
                            continuation.finish(throwing: CodexOutputEncodingFailure(stdout: out, stderr: stderr.finish()))
                        } else if !inv.measuresUsage, out.text.contains(where: { !$0.isWhitespace }) {
                            continuation.finish()
                        }
                    }
                }, stderr: { data in
                    if !data.isEmpty { activity?() }
                    _ = stderr.append(data)
                }, exited: { status, failure in
                    let out = stdout.finish(), err = stderr.finish()
                    let cause: Error?
                    if let failure {
                        cause = LLMError.underlying(message: "Codex process capture failed: \(failure)")
                    } else if !out.undecodable.isEmpty || !err.undecodable.isEmpty {
                        cause = CodexOutputEncodingFailure(stdout: out, stderr: err)
                    } else if status != 0 {
                        cause = CodexProcess.classifyCodexFailure(exitCode: status, stdout: out.text, stderr: err.text)
                    } else { cause = nil }
                    var payload: [String: JSONValue] = ["exitCode": .int(Int64(status)), "status": .string(cause == nil ? "completed" : "failed")]
                    if let cause { payload["cause"] = .string(ProviderFailure.diagnosticDescription(cause)) }
                    TurnTraceBus.fireFromContext(kind: "codex.process.exited", surface: inv.call.surface,
                        payload: .object(payload), turn: inv.call.turn)
                    if let cause { continuation.finish(throwing: cause) }
                    else { continuation.finish() }
                })
            } catch {
                continuation.finish(throwing: LLMError.underlying(message: "codex: \(error)"))
            }
        }
    }
}
