import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import MacNerves
import SenseCore
import Synchronization
// Blueprint: | `SwiftToolDispatcher+FileReads.swift` | Admitted file and metadata results and preview |

extension SwiftToolDispatcher {
    func requireNonSensitiveReadPath(turn: Turn, _ url: URL, tool: String) throws {
        guard connectorPathIsSensitiveData(url, dataRoot: dataRoot, turn: turn) else { return }
        throw AutonomyGateError.toolDenied(
            reason: "\(tool): '\(url.path)' is under a sensitive data sub-tree "
                + "(OAuth tokens, pairing secrets, provider credentials, trust policy). "
                + "Use the app's own actions such as app agent.introspect or memory.recall instead."
        )
    }

    func dispatchNormalizedFileRead(turn: Turn, invocation: ChatToolInvocation, tool: String, input: ReadFileArgs,
        metadata: [String: JSONValue], surface: String) async throws -> JSONValue {
        do {
            return try await impl_read_file(turn: turn, invocation: invocation, input: input, metadata: metadata, surface: surface)
        } catch {
            guard let need = fileOpsNeedEnvelope(invocation: invocation,
                tool: tool, mode: .read, path: input.path, error: error
            ) else { throw error }
            return need
        }
    }

    func dispatchNormalizedFileMetadata(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMetadataArgs,
        surface: String) async throws -> JSONValue {
        if try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
            return tool == "list_dir" ? try await impl_full_mac_list_dir(turn: turn, invocation: invocation, input: input, surface: surface)
                : try await impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: input.wire, surface: surface)
        }
        do {
            return try await impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: input)
        } catch {
            guard let need = fileOpsNeedEnvelope(invocation: invocation,
                tool: tool, mode: .read, path: input.filePath, error: error
            ) else { throw error }
            return need
        }
    }

    func impl_read_file(turn: Turn, invocation: ChatToolInvocation, input: ReadFileArgs, metadata: [String: JSONValue], surface: String? = nil) async throws -> JSONValue {
        let fullMac = if let surface { try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed } else { false }
        let path = input.path, wire = input.wire.merging(metadata) { value, _ in value }
        let address: String
        let raw: @Sendable (SenseReadOperation) async throws -> JSONValue
        if fullMac, let surface {
            address = path
            raw = { operation in
                try await self.impl_local_connector_tool(turn: turn, invocation: invocation.serving(sense: operation),
                    tool: "read_file", input: wire, surface: surface)
            }
        } else {
            let url = try await resolveTrustedFilePath(turn: turn, path)
            try requireNonSensitiveReadPath(turn: turn, url, tool: "read_file")
            address = url.path
            let fileInput = wire.merging(["path": .string(url.path)]) { _, new in new }
            let ctx = ConnectorActionContext(repoRoot: url.deletingLastPathComponent(), dataRoot: dataRoot,
                turn: turn, readOptions: .init(metadataOnly: invocation.metadataOnly, imageSink: invocation.imageSink))
            raw = { operation in
                var ctx = ctx
                ctx.turn = operation.turn
                return try await FileSystemActions.readFileContent(fileInput, ctx)
            }
        }
        if invocation.metadataOnly { return try await raw(invocation.senseOperation(turn: turn)) }
        let sources = Mutex(Set<String>())
        let studio = MakeStudio(dataRoot: dataRoot)
        let nativeReadSupported = FileReadSourceMaterial.nativeReadSupported(path: address)
        let result = try await SenseDoor.read(corner: .fileKind(URL(fileURLWithPath: address).pathExtension.lowercased()), address: address, input: wire,
            scope: turn.verifiedSessionID ?? "",
            nativeReadSupported: nativeReadSupported,
            fileAlreadyReadable: nativeReadSupported,
            operation: invocation.senseOperation(turn: turn),
            raw: { operation in
                let read = try await Self.heard(raw(operation))
                let files = read.objectValue?["files"]?.arrayValue?.compactMap { $0.objectValue?["result"] } ?? [read]
                for file in files {
                    guard let fields = file.objectValue, fields["ok"] != .bool(false),
                          let path = fields["path"]?.stringValue,
                          ["content", "excerpt"].contains(where: { fields[$0]?.stringValue?.isEmpty == false })
                              || fields["records"]?.arrayValue?.isEmpty == false,
                          let peer = try studio.version(at: URL(fileURLWithPath: path))?.peerID else { continue }
                    sources.withLock { _ = $0.insert("peer:" + peer) }
                }
                return read
            }, material: { result, _ in try Self.senseFileMaterial(result) })
        if ChatToolOutcome.outputLooksSuccessful(result) {
            for source in sources.withLock({ $0.sorted() }) { turn.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
        }
        let reply = ToolResult(result)
        if input.raw == true || input.wrong == true || invocation.readingRaw { return result }
        guard case .object(let object) = result else { return result }
        if object["ok"] == .bool(false), object["error_code"] == .string("bad_input"), object["path_kind"] == .string("directory"),
           input.wire == ["path": .string(path)], !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AppToolExecutor.doorRefusal("wrong_path_kind", "The path names a directory.",
                remedy: "correct_route", "List this directory.", next: ["action": .string("files.list"), "args": .object(["path": .string(path)])])
        }
        if fullMac {
            // A sense's own failure returns as itself: identity, provenance and repair.
            if object["ok"] == .bool(false), object["sense_provenance"] != nil { return result }
            if case .string? = object["content"] { return Self.fileReadPresentation(result, callerPath: path) }
            if case .string(let code)? = object["error_code"],
               ["file_changed", "bad_input", "window_too_small", "continuation_unavailable", "read_failed", "unsupported_file_type",
                   "invalid_utf8", "pdf_reading_disabled", "trust_policy_unavailable", "file_too_large", "encrypted_document",
                   "unreadable_document", "ocr_error"].contains(code) { return result }
        }
        if let pathMiss = filePathMissEnvelope(tool: "read_file", path: path, resultObject: object) {
            return pathMiss
        }
        if fullMac, case .string? = object["error"] { throw AutonomyGateError.toolDenied(reason: reply.failure ?? "") }
        return Self.fileReadPresentation(result, callerPath: path)
    }

    private static func heard(_ read: JSONValue) async throws -> JSONValue {
        guard var refusal = read.objectValue, refusal["error_code"] == .string("binary_file"),
              let path = refusal["path"]?.stringValue else { return read }
        let url = URL(fileURLWithPath: path)
        guard TelegramVoiceAudioPreparer.speechReadableExtensions.contains(url.pathExtension.lowercased()) else { return read }
        let speech = SwiftAppleSpeechTranscriber()
        guard speech.hasSpeechPermission else {
            refusal["speech"] = .string(TelegramVoiceTranscriptionError.speechPermissionDenied("not authorized").localizedDescription)
            return .object(refusal)
        }
        do {
            let text = try await speech.transcribe(fileAt: url).text
            var end = text.utf8.prefix(connectorReadFileDefaultMaxBytes).endIndex
            while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
            return .object(["ok": .bool(true), "status": .string("ok"), "path": .string(path), "read_mode": .string("speech"),
                            "content": .string(String(text.unicodeScalars[..<end])), "transcribed_by": .string("Apple Speech on this Mac"),
                            "truncated": .bool(end != text.endIndex)])
        } catch is CancellationError { throw CancellationError() }
        catch {
            refusal["speech"] = .string(error.localizedDescription)
            return .object(refusal)
        }
    }

    static func fileReadPresentation(_ result: JSONValue, callerPath: String) -> JSONValue {
        guard case .object(var object) = result else { return result }
        if case .object(var next)? = object["next"] {
            next["path"] = .string(callerPath)
            object["next"] = .object(next)
        }
        return .object(object)
    }

    func impl_file_metadata(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMetadataArgs) async throws -> JSONValue {
        let path = input.filePath
        let url = try await resolveTrustedFilePath(turn: turn, path, followFinalLink: tool != "file_info")
        try requireNonSensitiveReadPath(turn: turn, url, tool: tool)
        var patchedInput = input.wire
        patchedInput["path"] = .string(url.path)
        // Share bounded listing only after read-root and sensitive-path admission; connector routing must not widen approved roots.
        let ctx = ConnectorActionContext(
            repoRoot: tool == "file_info" ? url.deletingLastPathComponent() : url,
            dataRoot: dataRoot, turn: turn, readOptions: .init(metadataOnly: invocation.metadataOnly, imageSink: invocation.imageSink)
        )
        guard let result = LocalConnectorActions.fileSystemDefault.run(
            tool, input: patchedInput, ctx: ctx
        ) else {
            throw AutonomyGateError.toolDenied(reason: "\(tool) has no Swift local connector implementation")
        }
        // Workspace-relative and absolute paths have different trust resolution. Continue with the spelling that passed the gate; the connector snapshot
        // remains bound to the resolved directory.
        if case .object(var object) = result, case .object(var next)? = object["next"] {
            next["path"] = .string(path)
            object["next"] = .object(next)
            return .object(object)
        }
        return result
    }

    /// Preview checks through the file reader's own fences and parser. No sense growth, image delivery, dispatch ledger, provider, command or write runs.
    func fileReadPreviewRefusal(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String) async -> JSONValue? {
        guard ["read_file", "list_dir", "file_info", "file_excerpt"].contains(tool) else { return nil }
        var path = input["path"]?.stringValue
        if tool == "list_dir", path?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { path = "." }
        do {
            let invocation = invocation.with(\.metadataOnly, true)
            let read: () async throws -> JSONValue = {
                if tool == "read_file" {
                    let args = try DoorSchemaBuilder<ReadFileArgs>().decode(input)
                    return try await self.impl_read_file(turn: turn, invocation: invocation, input: args,
                                                        metadata: input.filter { $0.key.hasPrefix("__") }, surface: surface)
                }
                if try await self.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed || tool == "file_excerpt" {
                    let wire = tool == "list_dir" ? try DoorSchemaBuilder<ListDirArgs>().decode(input).wire : input
                    return try await self.impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: wire, surface: surface)
                }
                if tool == "list_dir" {
                    let args = try DoorSchemaBuilder<ListDirArgs>().decode(input)
                    return try await self.impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: args)
                }
                let args = try DoorSchemaBuilder<FileInfoArgs>().decode(input)
                return try await self.impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: args)
            }
            let result = try await read()
            return ChatToolOutcome.outputLooksSuccessful(result) ? nil : ChatToolOutcome.normalizedFailure(result, tool: tool)
        } catch {
            if let need = fileOpsNeedEnvelope(invocation: invocation, tool: tool, mode: .read, path: path, error: error) { return need }
            return ChatToolOutcome.failure(error: error, tool: tool)
        }
    }
}
