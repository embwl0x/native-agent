import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import MacNerves
import SenseCore
import Synchronization
// Blueprint: | `ToolDispatcher+FileReads.swift` | Admitted file reads and previews, marking the source of words, pixels and sound from another author |

extension ToolDispatcher {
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
                mode: .read, path: input.path, error: error
            ) else { throw error }
            return need
        }
    }

    func dispatchNormalizedFileMetadata(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMetadataArgs,
        surface: String) async throws -> JSONValue {
        let result: JSONValue
        if try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
            result = tool == "list_dir" ? try await impl_full_mac_list_dir(turn: turn, invocation: invocation, input: input, surface: surface)
                : try await impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: input.wire, surface: surface)
        } else {
            do {
                result = try await impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
            } catch {
                guard let need = fileOpsNeedEnvelope(invocation: invocation, mode: .read, path: input.filePath, error: error) else { throw error }
                return need
            }
        }
        if tool == "list_dir", let content = invocation.readContent, let fields = result.objectValue {
            if let at = fields["observed_at"] { content.record(.object(["observed_at": at]), content: .object([:])) }
            if let after = fields["next"]?.objectValue?["after"], let place = after.stringValue?.split(separator: "/").last {
                content.record(after, content: .string("listing/\(place)"))
            }
        }
        return result
    }

    func impl_read_file(turn: Turn, invocation: ChatToolInvocation, input: ReadFileArgs, metadata: [String: JSONValue], surface: String? = nil) async throws -> JSONValue {
        let fullMac = if let surface { try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed } else { false }
        if input.paths != nil || input.sheet == true || input.path?.hasPrefix(FileSystemActions.Original.prefix) == true {
            guard invocation.metadataOnly || turn.execution != nil else {
                throw ToolFailureError("I need a turn to hold a comparison sheet.", effects: .none, code: "no_turn")
            }
            let original = input.path.flatMap { turn.execution?.original($0) }
            if input.path?.hasPrefix(FileSystemActions.Original.prefix) == true, original == nil {
                throw ToolFailureError("That number has no original in this turn. Read the set again.", effects: .none, code: "unknown_picture")
            }
            let (result, originals) = try await FileSystemActions.pictureSheet(input.wire, original: original, sink: invocation.imageSink,
                                                                               preview: invocation.metadataOnly, session: turn.verifiedSessionID ?? turn.session) { given in
                let url: URL
                if fullMac, given != "docs", !given.hasPrefix("docs/") {
                    url = NativeAgentWorkspaceRoot.resolveFileMutationPath(given, dataRoot: self.dataRoot)
                } else {
                    url = try await self.resolveTrustedFilePath(turn: turn, given)
                }
                try self.requireNonSensitiveReadPath(turn: turn, url, tool: "read_file")
                return url
            }
            guard !invocation.metadataOnly else { return result }
            mark(try peers(in: result, turn: turn), read: result, turn: turn)
            turn.execution?.keepOriginals(originals)
            return await kept(result, turn: turn)
        }
        guard let path = input.path else { throw ToolFailureError("I need a path.", effects: .none, code: "bad_input") }
        let wire = input.wire.merging(metadata) { value, _ in value }
        let address: String
        let raw: @Sendable (SenseReadOperation) async throws -> JSONValue
        if fullMac, let surface {
            address = path
            raw = { operation in
                try await self.impl_local_connector_tool(turn: turn, invocation: invocation.serving(sense: operation),
                    tool: "read_file", input: wire, surface: surface)
            }
        } else {
            let watchMetadata = invocation.metadataOnly && invocation.passiveObservation
            let url = try await resolveTrustedFilePath(turn: turn, path, followFinalLink: !watchMetadata)
            if watchMetadata, path.hasPrefix("/"), url.path != URL(fileURLWithPath: path).standardizedFileURL.path {
                throw SenseFailure(code: "source_denied", message: "The watched path must retain its requested address.")
            }
            try requireNonSensitiveReadPath(turn: turn, url, tool: "read_file")
            address = url.path
            let fileInput = wire.merging(["path": .string(url.path)]) { _, new in new }
            let ctx = ConnectorActionContext(repoRoot: url.deletingLastPathComponent(), dataRoot: dataRoot,
                turn: turn, readOptions: .init(metadataOnly: invocation.metadataOnly, watchMetadata: watchMetadata, imageSink: invocation.imageSink,
                                              search: MemoryStore.search(at: dataRoot)))
            raw = { operation in
                var ctx = ctx
                ctx.turn = operation.turn
                return try await FileSystemActions.readFileContent(fileInput, ctx)
            }
        }
        if invocation.metadataOnly { return try await raw(invocation.senseOperation(turn: turn)) }
        if input.at != nil || input.crop != nil || input.interval != nil {
            let look = try await raw(invocation.senseOperation(turn: turn))
            mark(try peers(in: look, turn: turn), read: look, turn: turn)
            return await kept(look, turn: turn)
        }
        let sources = Mutex(Set<String>())
        let nativeReadSupported = FileReadSourceMaterial.nativeReadSupported(path: address)
        let seen = try await SenseDoor.read(corner: .fileKind(URL(fileURLWithPath: address).pathExtension.lowercased()), address: address, input: wire,
            scope: turn.verifiedSessionID ?? "",
            nativeReadSupported: nativeReadSupported,
            fileAlreadyReadable: nativeReadSupported,
            operation: invocation.senseOperation(turn: turn),
            raw: { operation in
                let read = try await raw(operation)
                let peers = try self.peers(in: read, turn: turn)
                sources.withLock { $0.formUnion(peers) }
                return read
            }, material: { result, _ in try Self.senseFileMaterial(result) })
        mark(sources.withLock { $0 }, read: seen, turn: turn)
        let result = await kept(seen, turn: turn)
        let reply = ToolResult(result)
        if input.raw == true || input.wrong == true || invocation.readingRaw { return result }
        guard case .object(let object) = result else { return result }
        if object["ok"] == .bool(false), object["error_code"] == .string("bad_input"), object["path_kind"] == .string("directory"),
           input.wire == ["path": .string(path)], !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AppToolExecutor.doorRefusal("wrong_path_kind", "The path names a directory.",
                remedy: "correct_route", "List this directory.", next: ["action": .string("files.list"), "args": .object(["path": .string(path)])])
        }
        if fullMac {
            if object["ok"] == .bool(false), object["sense_provenance"] != nil { return result }
            if case .string? = object["content"] { return Self.fileReadPresentation(result, callerPath: path) }
            if case .string(let code)? = object["error_code"],
               ["file_changed", "directory_changed", "binary_file", "bad_input", "window_too_small", "continuation_unavailable", "read_failed", "unsupported_file_type",
                   "invalid_utf8", "pdf_reading_disabled", "word_reading_disabled", "trust_policy_unavailable", "file_too_large", "encrypted_document",
                   "unreadable_document", "ocr_error"].contains(code) { return result }
        }
        if let pathMiss = filePathMissEnvelope(tool: "read_file", path: path, resultObject: object) {
            return pathMiss
        }
        if fullMac, case .string? = object["error"] { throw AutonomyGateError.toolDenied(reason: reply.failure ?? "") }
        return Self.fileReadPresentation(result, callerPath: path)
    }

    private func peers(in read: JSONValue, turn: Turn) throws -> Set<String> {
        let studio = MakeStudio(dataRoot: dataRoot)
        var peers: Set<String> = []
        for file in read.objectValue?["files"]?.arrayValue?.compactMap({ $0.objectValue?["result"] }) ?? [read] {
            guard let fields = file.objectValue, fields["ok"] != .bool(false),
                  let path = fields["path"]?.stringValue,
                  ["content", "excerpt"].contains(where: { fields[$0]?.stringValue?.isEmpty == false })
                      || fields["nearest"] != nil || fields["records"]?.arrayValue?.isEmpty == false || fields["image_pixels"] == .bool(true)
                      || fields["sound"]?.objectValue != nil else { continue }
            if let session = turn.session { FilesRead.shared.read([path], in: session) }
            guard let made = try studio.piece(at: URL(fileURLWithPath: path)) else { continue }
            turn.seePiece(made.ref, version: made.version.n)
            if let peer = made.version.peerID { peers.insert("peer:" + peer) }
        }
        return peers
    }

    private func mark(_ peers: Set<String>, read: JSONValue, turn: Turn) {
        guard ChatToolOutcome.outputLooksSuccessful(read) else { return }
        for peer in peers.sorted() { turn.peerSteering?.mark(dataRoot: dataRoot, peer: peer) }
    }

    static func fileReadPresentation(_ result: JSONValue, callerPath: String) -> JSONValue {
        guard case .object(var object) = result else { return result }
        if case .object(var next)? = object["next"] {
            next["path"] = .string(callerPath)
            object["next"] = .object(next)
        }
        return .object(object)
    }

    func impl_file_metadata(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMetadataArgs, surface: String) async throws -> JSONValue {
        let path = input.filePath
        let url = try await resolveTrustedFilePath(turn: turn, path, followFinalLink: tool != "file_info")
        try requireNonSensitiveReadPath(turn: turn, url, tool: tool)
        var patchedInput = input.wire
        patchedInput["path"] = .string(url.path)
        let ctx = ConnectorActionContext(
            repoRoot: tool == "file_info" ? url.deletingLastPathComponent() : url,
            dataRoot: dataRoot, turn: turn, surface: surface, readOptions: .init(metadataOnly: invocation.metadataOnly, imageSink: invocation.imageSink)
        )
        guard let result = await LocalConnectorActions.fileSystemDefault.run(
            tool, input: patchedInput, ctx: ctx
        ) else {
            throw AutonomyGateError.toolDenied(reason: "\(tool) has no Swift local connector implementation")
        }
        return Self.fileReadPresentation(result, callerPath: path)
    }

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
                    return try await self.impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: args, surface: surface)
                }
                let args = try DoorSchemaBuilder<FileInfoArgs>().decode(input)
                return try await self.impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: args, surface: surface)
            }
            let result = try await read()
            return ChatToolOutcome.outputLooksSuccessful(result) ? nil : ChatToolOutcome.normalizedFailure(result, tool: tool)
        } catch {
            if let need = fileOpsNeedEnvelope(invocation: invocation, mode: .read, path: path, error: error) { return need }
            return ChatToolOutcome.failure(error: error, tool: tool)
        }
    }
}
