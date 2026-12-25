import Dispatch
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConnectorDispatcher.swift` | Read-only connector dispatch admission, argument identity, execution and audit |

public actor ConnectorDispatcher {
    private let dataRoot: URL
    private let localActions: LocalConnectorActions?
    private let timeout: TimeInterval

    public init(
        timeout: TimeInterval = 60,
        dataRoot: URL = defaultDataRoot(),
        localActions: LocalConnectorActions? = nil
    ) {
        self.timeout = timeout
        self.dataRoot = dataRoot
        self.localActions = localActions
    }

    public func dispatch(
        tool: String,
        input: [String: JSONValue],
        ctx: DispatchContext,
        dryRun: Bool
    ) async throws -> DispatchResult {
        let trimmed = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let runId = UUID().uuidString.lowercased()
        let startedAt = NativeTimestampFormat.flooredOptionalMicrosecondUTCOffset(Date())
        var argsHash = ""
        do {
            argsHash = String(try JSONValue.object(input).serializedSHA256().prefix(16))
            guard !trimmed.isEmpty else { throw DispatcherError.missingTool }
            if !ctx.extra.isEmpty { _ = try JSONValue.object(ctx.extra).serializedData(pretty: false) }
        } catch {
            let result = DispatchResult(
                ok: false, tool: trimmed, status: "failed", output: nil,
                error: DispatchError(
                    code: "invalid_input",
                    message: error.localizedDescription,
                    tool: trimmed.isEmpty ? nil : trimmed,
                    argsHash: argsHash.isEmpty ? nil : argsHash,
                    recoverable: false
                ),
                executed: false, verifyPassed: nil, durationUs: 0,
                argsHash: argsHash, effectiveAutonomy: "", autonomySource: "",
                providerMatch: true, runId: runId, startedAt: startedAt
            )
            await tryWriteLedger(result, ctx: ctx, input: input)
            throw error
        }

        if let actions = localActions, let handler = actions.readOnlyHandler(trimmed) {
            return await runNativeAction(
                handler: handler, trivialVerify: actions.isTrivialVerify(trimmed), argsHash: argsHash,
                tool: trimmed,
                input: input,
                ctx: ctx,
                dryRun: dryRun,
                runId: runId,
                startedAt: startedAt
            )
        }

        let err = DispatchError(
            code: "native_handler_missing",
            message: "No handler for action '\(trimmed)'",
            tool: trimmed,
            argsHash: argsHash,
            recoverable: false
        )
        let result = DispatchResult(
            ok: false,
            tool: trimmed,
            status: "failed",
            output: nil,
            error: err,
            executed: false,
            verifyPassed: nil,
            durationUs: 0,
            argsHash: argsHash,
            effectiveAutonomy: "never",
            autonomySource: "native_handler_missing",
            providerMatch: false,
            runId: runId,
            startedAt: startedAt
        )
        await tryWriteLedger(result, ctx: ctx, input: input)
        return result
    }

    private func runNativeAction(
        handler: @escaping ConnectorInvocation, trivialVerify: Bool, argsHash: String,
        tool: String,
        input: [String: JSONValue],
        ctx: DispatchContext,
        dryRun: Bool,
        runId: String,
        startedAt: String
    ) async -> DispatchResult {
        let connectorCtx = ConnectorActionContext.fromDispatch(ctx)

        let effective = "auto"
        let autonomySource = "native"

        if dryRun {
            let result = DispatchResult(
                ok: true, tool: tool, status: "dry_run", output: nil, error: nil,
                executed: false, verifyPassed: nil, durationUs: 0,
                argsHash: argsHash, effectiveAutonomy: effective, autonomySource: autonomySource,
                providerMatch: true, runId: runId, startedAt: startedAt
            )
            await tryWriteLedger(result, ctx: ctx, input: input)
            return result
        }

        let t0 = DispatchClockMonotonic.now()
        let raw: JSONValue
        if ["read_file", "file_excerpt", "list_dir", "file_info"].contains(tool) {
            do {
                raw = try await BoundedWait.run(seconds: timeout, reason: "file read", deadlines: ctx.deadlines) { _ in
                    await withTaskExecutorPreference(DispatchQueue.global(qos: .userInitiated)) {
                        await handler(input, connectorCtx)
                    }
                }
            } catch is CancellationError {
                raw = Self.fileWaitFailure(.cancelled, message: "I stopped waiting for the files.")
            } catch is BoundedWaitTimeout {
                raw = Self.fileWaitFailure(.timeout, message: "I couldn’t read the files in time. Check folder access and whether the drive is available.")
            } catch {
                raw = Self.fileWaitFailure(.failed, message: error.localizedDescription)
            }
        } else {
            raw = await handler(input, connectorCtx)
        }
        let elapsedUs = DispatchClockMonotonic.elapsedMicros(since: t0)

        let reply = ToolResult(raw)
        let outcome = reply.outcome
        let isPartial = !reply.carriesFailureEvidence
            && (reply.said("partial") || reply.payload.objectValue?["partial"] == .bool(true))
        var errorCode: String? = nil
        var errorMessage = ""
        if case .object(let obj) = reply.payload {
            if case .string(let s)? = obj["error_code"], !s.isEmpty { errorCode = s }
            if case .string(let s)? = obj["error"] { errorMessage = s }
        }

        let status: String
        let dispatchError: DispatchError?
        let verifyPassed: Bool?
        if isPartial {
            status = "partial"
            dispatchError = nil
            verifyPassed = nil
        } else if outcome == .succeeded {
            status = "ok"
            dispatchError = nil
            verifyPassed = trivialVerify ? true : nil
        } else {
            status = outcome.rawValue
            verifyPassed = nil
            dispatchError = DispatchError(
                code: errorCode ?? "handler_raised",
                message: errorMessage.isEmpty ? "native action failed" : errorMessage,
                tool: tool,
                argsHash: argsHash,
                recoverable: true
            )
        }

        let result = DispatchResult(
            ok: outcome == .succeeded || isPartial,
            tool: tool,
            status: status,
            output: reply.payload,
            error: dispatchError,
            executed: true,
            verifyPassed: verifyPassed,
            durationUs: elapsedUs,
            argsHash: argsHash,
            effectiveAutonomy: effective,
            autonomySource: autonomySource,
            providerMatch: true,
            runId: runId,
            startedAt: startedAt
        )
        await tryWriteLedger(result, ctx: ctx, input: input)
        return result
    }

    private static func fileWaitFailure(_ outcome: ChatToolOutcome.ExactResultClass, message: String) -> JSONValue {
        .object([
            "ok": .bool(false), "result_class": .string(outcome.rawValue),
            "error_code": .string(outcome == .failed ? "handler_raised" : outcome.rawValue), "error": .string(message),
        ])
    }

    private func tryWriteLedger(
        _ result: DispatchResult,
        ctx: DispatchContext,
        input: [String: JSONValue]
    ) async {
        do {
            let hash: JSONValue = result.argsHash.isEmpty ? .null : .string(result.argsHash)
            var payload: [String: JSONValue] = [
                "id":                 .string(UUID().uuidString.lowercased()),
                "kind":               .string("dispatch"),
                "tool":               .string(result.tool),
                "surface":            .string(ctx.surface),
                "persona":            .string(ctx.persona),
                "run_id":             .string(result.runId),
                "input_summary":      .string(truncateForTrace(.object(input))),
                "args_hash":          hash,
                "status":             .string(result.status),
                "verify_passed":      result.verifyPassed.map { JSONValue.bool($0) } ?? .null,
                "duration_ms":        .int(Int64(result.durationMs)),
                "duration_us":        .int(Int64(result.durationUs)),
                "effective_autonomy": result.effectiveAutonomy.isEmpty ? .null : .string(result.effectiveAutonomy),
                "autonomy_source":    result.autonomySource.isEmpty ? .null : .string(result.autonomySource),
                "provider_match":     .bool(result.providerMatch),
                "error":              .null,
                "createdAt":          .string(result.startedAt),
                "emitted_by":         .string("swift_dispatcher"),
            ]
            if let err = result.error {
                payload["error"] = .object([
                    "code":        .string(err.code),
                    "message":     .string(err.message),
                    "tool":        .string(err.tool ?? result.tool),
                    "args_hash":   err.argsHash.map(JSONValue.string) ?? hash,
                    "recoverable": .bool(err.recoverable),
                ])
            }
            payload["executed"] = .bool(result.executed)
            let id = UUID().uuidString.lowercased()
            let event = TurnTraceEvent(
                kind: "dispatch",
                title: "tool:\(result.tool)",
                status: result.status,
                payload: .object(payload),
                id: id,
                createdAt: result.startedAt, turn: ctx.turn
            )
            try await TurnTracePersistLane(dataRootOverride: dataRoot).appendChecked(event)
        } catch {
            nativeLog("[dispatch] %@'s %@ row was not recorded: %@", result.tool, result.status, error.localizedDescription)
        }
    }
}

private func truncateForTrace(_ value: JSONValue, maxChars: Int = 200) -> String {
    let s: String
    do { s = try value.serialize(pretty: false) }
    catch { return "[trace serialization unavailable: \(error.localizedDescription)]" }
    let prefix = s.prefix(maxChars)
    return prefix.endIndex == s.endIndex ? s : String(prefix) + "...(truncated)"
}
