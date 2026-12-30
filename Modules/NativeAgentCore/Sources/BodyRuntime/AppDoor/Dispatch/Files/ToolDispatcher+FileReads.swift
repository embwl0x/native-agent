import CoreGraphics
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

    static func readFile(_ context: ActionContext, _ input: ReadFileArgs) async throws -> JSONValue {
        do {
            return try await context.client.impl_read_file(turn: context.turn, invocation: context.invocation, input: input,
                metadata: context.transportMetadata, surface: context.surface)
        } catch {
            guard let need = context.client.fileOpsNeedEnvelope(invocation: context.invocation, mode: .read, path: input.path, error: error) else { throw error }
            return need
        }
    }

    static func readFileMetadata(_ context: ActionContext, _ input: some FileMetadataArgs) async throws -> JSONValue {
        let client = context.client, turn = context.turn, invocation = context.invocation, tool = context.tool, surface = context.surface
        invocation[FileActions.Touch.self]?(turn.act, tool, .read, [input.filePath])
        let result: JSONValue
        if try await client.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
            result = tool == "list_dir" ? try await client.impl_full_mac_list_dir(turn: turn, invocation: invocation, input: input, surface: surface)
                : try await client.impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: input.wire, surface: surface)
        } else {
            do {
                result = try await client.impl_file_metadata(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
            } catch {
                guard let need = client.fileOpsNeedEnvelope(invocation: invocation, mode: .read, path: input.filePath, error: error) else { throw error }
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

    private func readPaths(_ paths: [String], turn: Turn, invocation: ChatToolInvocation, metadata: [String: JSONValue],
                           surface: String?) async throws -> JSONValue {
        let reader = DoorSchemaBuilder<ReadFileArgs>()
        var rows: [JSONValue] = [], pending: [JSONValue] = []
        var read: [String] = [], opened: [String] = []
        for path in paths.prefix(Sight.onSheet) {
            try Task.checkCancellation()
            let result: JSONValue
            do {
                let single = try reader.decode(["path": .string(path)])
                result = try await impl_read_file(turn: turn, invocation: invocation, input: single, metadata: metadata, surface: surface)
            } catch is CancellationError { throw CancellationError() }
            catch {
                if invocation.metadataOnly { throw error }
                result = ChatToolOutcome.failure(error: error, tool: "read_file", effects: .none)
            }
            if ChatToolOutcome.wasCancelled(result) { throw CancellationError() }
            var member = LocalToolImage.collecting(result, into: &pending)
            if ChatToolOutcome.outputLooksSuccessful(result) {
                read.append(path)
                if LocalToolImage.pending(result) == nil { opened.append(path) }
            } else if var fields = member.objectValue, fields["next_call"] != nil {
                for key in ["remedy", "path", "path_kind", "parent_exists", "nearest_existing_ancestor", "sense_provenance"] { fields[key] = nil }
                member = .object(fields)
            }
            rows.append(.object(["name": .string(path), "result": member]))
        }
        var fields: [String: JSONValue] = ["files": .array(rows), "matched": .int(Int64(paths.count)), "ok": .bool(!read.isEmpty)]
        if !invocation.metadataOnly { invocation[FileActions.Touch.self]?(turn.act, "read_file", .read, opened) }
        if read.isEmpty { fields["error"] = .string("I couldn't read any of these files. See each file's result.") }
        if rows.count < paths.count {
            fields["has_more"] = .bool(true)
            fields["next"] = .object(["paths": .array(paths.dropFirst(rows.count).map(JSONValue.string))])
        }
        LocalToolImage.continuing(pending, in: &fields)
        return .object(fields)
    }

    func impl_read_file(turn: Turn, invocation: ChatToolInvocation, input: ReadFileArgs, metadata: [String: JSONValue], surface: String? = nil) async throws -> JSONValue {
        if let paths = input.paths, input.sheet != true,
           paths.contains(where: { VerifiedImageRead.imageMIME(forExtension: ($0 as NSString).pathExtension) == nil }) {
            return try await readPaths(paths, turn: turn, invocation: invocation, metadata: metadata, surface: surface)
        }
        let fullMac = if let surface { try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed } else { false }
        var sent: FileSystemActions.PictureSheet.Map?
        if input.crop != nil, let path = input.path, path.hasPrefix("/"), FileSystemActions.Original.sheetID(path) != nil {
            let url = if fullMac { NativeAgentWorkspaceRoot.resolveFileMutationPath(path, dataRoot: dataRoot) }
                else { try await resolveTrustedFilePath(turn: turn, path) }
            try requireNonSensitiveReadPath(turn: turn, url, tool: "read_file")
            sent = ChatGeneratedImageArtifacts.sheetMap(url, dataRoot: dataRoot)
        }
        if sent != nil || input.paths != nil || input.sheet == true || input.path?.hasPrefix(FileSystemActions.Original.prefix) == true {
            guard invocation.metadataOnly || turn.execution != nil else {
                throw ToolFailureError("I need a turn to hold a comparison sheet.", effects: .none, code: "no_turn")
            }
            let path = input.path ?? ""
            let surface = surface ?? ""
            let store = turn[FileSystemActions.Listings.self]
            let held = try await turn.execution?.sheet(path, turn: turn, surface: surface)
            var original = held?.original(path)
            var mapped: (path: String, crop: CGRect)?
            if input.crop != nil, sent != nil || path == held?.address {
                let map = sent ?? held?.map
                guard let choice = try map?.selection(FileSystemActions.crop(input.wire)) else {
                    throw ToolFailureError("The crop must point to one picture.", effects: .none, code: "bad_input")
                }
                original = choice.original
                mapped = (sent == nil ? path + "/" + String(choice.number) : choice.original.path, choice.crop)
            }
            if path.hasPrefix(FileSystemActions.Original.prefix), original == nil,
               held.map({ path == $0.address || path == $0.address + "/next" }) != true {
                throw ToolFailureError("I don't have that sheet or number here. Read the set again.", effects: .none, code: "unknown_picture")
            }
            let (result, sheet) = try await FileSystemActions.pictureSheet(input.wire, held: held, turn: turn, surface: surface,
                original: original, mapped: mapped, sink: invocation.imageSink, preview: invocation.metadataOnly) { given in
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
            let known = sheet?.page.map { $0.original.path } ?? result.objectValue?["file"]?.stringValue.map { [$0] }
            if LocalToolImage.pending(result) == nil { invocation[FileActions.Touch.self]?(turn.act, "read_file", .read, known) }
            mark(try peers(in: result, turn: turn), read: result, turn: turn)
            if let original, let image = result.objectValue?["name"]?.stringValue {
                turn.execution?.keepDetail(original, image: image)
            }
            if let sheet {
                guard let reader = store?.bind(turn, surface) else {
                    throw ToolFailureError("I couldn't hold these pictures in this turn.", effects: .none, code: "no_turn")
                }
                turn.execution?.keepSheet(sheet, reader: reader)
                if let map = sheet.map, let id = result.objectValue?["name"]?.stringValue {
                    try ProviderToolResultRecoveryStore.keepMap(map, id: id, dataRoot: dataRoot)
                }
            }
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
        let readFile: @Sendable (SenseReadOperation) async throws -> JSONValue = { operation in
            let read = try await raw(operation)
            let paths = input.match == nil ? [path] : Self.memberPaths(read)
            if input.match != nil || LocalToolImage.pending(read) == nil { invocation[FileActions.Touch.self]?(turn.act, "read_file", .read, paths) }
            return read
        }
        if input.at != nil || input.crop != nil || input.interval != nil {
            let look = try await readFile(invocation.senseOperation(turn: turn))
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
                let read = try await readFile(operation)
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

    private static func memberPaths(_ result: JSONValue) -> [String]? {
        guard let fields = result.objectValue, let rows = fields["files"]?.arrayValue, fields["query"] == nil,
              LocalToolImage.pending(result) == nil else { return nil }
        let paths = rows.compactMap { row -> String? in
            guard let file = row.objectValue?["result"]?.objectValue, file["ok"] != .bool(false) else { return nil }
            return file["path"]?.stringValue
        }
        return paths.count == rows.count ? paths : nil
    }

    private func peers(in read: JSONValue, turn: Turn) throws -> Set<String> {
        let studio = MakeStudio(dataRoot: dataRoot)
        var peers: Set<String> = []
        for file in read.objectValue?["files"]?.arrayValue?.compactMap({ $0.objectValue?["result"] }) ?? [read] {
            guard let fields = file.objectValue, fields["ok"] != .bool(false),
                  let path = (fields["read_mode"] == .string("sheet_original") ? fields["file"] : fields["path"])?.stringValue,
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
