import MacNerves
import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore

// Blueprint: | `AppToolExecutor+Make.swift` | `AppToolExecutor`; Studio versions, intake and workspace-fenced reply images |

extension AppToolExecutor {
    /// A nil ref reads the shelf; an empty ref reads the newest piece, as make.read declares.
    @MainActor
    func readMake(ref: String?, offset: Int = 0) async -> JSONValue {
        let studio = MakeStudio(dataRoot: securityCenter.dataRoot)
        do {
            return try await Task.detached(priority: .userInitiated) {
                guard let ref else { return try studio.shelfPage(offset: offset) }
                let found = try (ref.isEmpty ? studio.newestMeta() : studio.readMeta(ref))
                guard let meta = found else {
                    return Self.failure("unknown_ref", ref.isEmpty ? "Nothing is in Make yet." : "No Make ref is called \(ref).",
                        extra: ["try_instead": .object(["page": .string("make")]), "remedy": .object(["kind": .string("correct_route"),
                            "instruction": .string("Read Make's shelf to choose a retained ref."),
                            "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("make")])])])])
                }
                return studio.receipt(meta)
            }.value
        } catch {
            return Self.ownedFailure(error, code: "make_unreadable", owner: studio.root.path,
                instruction: "Repair the named Make metadata or storage error, then read the shelf again; no empty shelf was established.",
                next: ["page": .string("make")], effects: .none)
        }
    }

    @MainActor
    func runStudioIntakeRead(input: [String: JSONValue], surface: String) async -> JSONValue {
        guard MemoryRecordDisclosurePolicy.localPrivateSurfaces.contains(MemoryRecordDisclosurePolicy.canonicalSurface(surface)) else {
            return Self.failure("private_surface_required", "Studio intake is available only on private surfaces.")
        }
        let root = securityCenter.dataRoot
        do {
            let offset: Int
            // An ability's JavaScript numbers arrive as doubles; a whole one is the integer it says.
            if let exact = input["offset"]?.exactIntegerValue { offset = exact }
            else if input["offset"] == nil { offset = 0 }
            else { throw PersistenceCoreError.ioFailure("Studio intake offset must be an integer.") }
            return try await SwiftNativeStudioStore(dataRoot: root).encounterIntakePage(
                kind: input["kind"]?.scalarText ?? "", offset: offset, snapshot: input["snapshot"]?.scalarText)
        } catch {
            return Self.failure("studio_intake_unavailable", error.localizedDescription, extra: ["effects": .string("none")])
        }
    }

    func runMake(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let root = securityCenter.dataRoot
        let studio = MakeStudio(dataRoot: root)
        let ref = input["ref"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if verb == "read" {
            return await readMake(ref: ref)
        }
        if verb == "remove" {
            do {
                let versions = try studio.remove(ref)
                return .object(["status": .string("ok"), "ref": .string(ref), "removed_versions": .int(Int64(versions)),
                    "detail": .string("\(ref) and its \(versions) version\(versions == 1 ? "" : "s") are in the Trash.")])
            } catch let refusal as MakeStudio.Refusal {
                return Self.failure(refusal.reason, refusal.message)
            } catch {
                return Self.ownedFailure(error, code: "make_remove_failed", owner: studio.root.path,
                    instruction: "Read Make's shelf to see whether the piece is still there before removing it again.",
                    next: ["page": .string("make")], effects: .unknown)
            }
        }
        guard ref != MakeStudio.tableRef else {
            return Self.failure("table_actions_required", "Change the table with table.put, table.cross or table.remove. Nothing was written.")
        }
        let path = input["path"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let file: URL
        let candidate = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        var written: URL?
        defer { if let written { try? FileManager.default.removeItem(at: written.deletingLastPathComponent()) } }
        if path.isEmpty {
            guard case .string(let content)? = input["content"], !content.isEmpty else {
                return Self.failure("invalid_input", "Pass path (a file to add) or content (the words to save). New pieces with content need a file name in name.")
            }
            guard content.utf8.count <= MakePreviewFace.wordsLimit else {
                return Self.failure("invalid_input", "content is over 2 MB; write it to a file and pass path instead.")
            }
            let name: String
            if input["name"] == nil, !ref.isEmpty {
                do {
                    guard let version = try studio.readMeta(ref)?.versions.last else {
                        return Self.failure("unknown_ref", "No Make version was found for \(ref). Nothing was added.")
                    }
                    name = version.filename ?? version.file
                } catch {
                    return Self.ownedFailure(error, code: "make_unreadable", owner: studio.root.path,
                        instruction: "Repair the named Make metadata or storage error before adding a version.",
                        next: ["page": .string("make"), "item": .string(ref)], effects: .none)
                }
            } else {
                var given = URL(fileURLWithPath: input["name"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").lastPathComponent
                if !given.isEmpty, !given.hasPrefix("."), URL(fileURLWithPath: given).pathExtension.isEmpty { given += "." + Self.makeFileType(content) }
                name = given
                guard !name.isEmpty, name != "/", !name.hasPrefix("."), !URL(fileURLWithPath: name).pathExtension.isEmpty else {
                    return Self.failure("invalid_input", "Pass name with a file type, such as board.html or notes.md. Omit name to keep an existing ref's file type.")
                }
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("make-" + UUID().uuidString, isDirectory: true)
            let staged = folder.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                written = staged
                try Data(content.utf8).write(to: staged, options: .atomic)
            } catch {
                var effects = ToolFailureError.Effects.none
                if written != nil {
                    written = nil
                    do { try FileManager.default.removeItem(at: folder) }
                    catch let cleanup as CocoaError where cleanup.code == .fileNoSuchFile || cleanup.code == .fileReadNoSuchFile {}
                    catch { effects = .partial }
                }
                return Self.failure("make_add_failed", "The words could not be staged for Make: " + error.localizedDescription + " Nothing was added.",
                    extra: ["effects": .string(effects.rawValue)])
            }
        }
        if let written {
            file = written
        } else if turn.makeRegistration?.generatedImagePaths.contains(candidate.path) == true,
           (try? candidate.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
           !connectorPathIsSensitiveData(candidate, dataRoot: root, turn: turn) {
            // Only the native receipt's actual outputs have this provenance; every arbitrary file still goes through the workspace fence.
            file = candidate
        } else {
            switch await SwiftNativeSecurityCenter.fencedAttachment(path, dataRoot: root, turn: turn) {
            case .success(let found): file = found
            case .failure(let refusal): return Self.failure(refusal.reason, refusal.detail)
            }
        }
        do {
            // A table the user changed in the window is laid as their edit of the version on screen (`Turn.personEditOf`).
            let added = try studio.add(file, ref: ref.isEmpty ? nil : ref,
                prompt: input["prompt"]?.scalarText, model: input["model"]?.scalarText, personEditOf: turn.personEditOf)
            if added.version.personEditOf != nil {
                AbilityStore(dataRoot: root).signal("make.changed", ["ref": .string(added.ref), "version": .int(Int64(added.version.n))])
            }
            return .object(["status": .string("ok"), "ref": .string(added.ref), "version": .int(Int64(added.version.n)),
                            "path": .string(studio.url(added.ref, added.version).path)])
        } catch let refusal as MakeStudio.Refusal {
            return Self.failure(refusal.reason, refusal.message,
                extra: ["remedy": .object(["kind": .string("inspect"),
                    "instruction": .string("Read Make's shelf before choosing a destination; omit ref only for a new piece."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("make")])])])])
        } catch {
            return Self.ownedFailure(error, code: "make_add_failed", owner: studio.root.path,
                instruction: "Read Make's retained versions and resolve the reported storage error before adding another copy; this add was not verified.",
                next: ref.isEmpty ? ["page": .string("make")] : ["page": .string("make"), "item": .string(ref)], effects: .unknown)
        }
    }

    @concurrent func runTable(verb: String, input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let by: String
        if case .tap? = turn.personAct?.by { by = "owner" } else { by = "agent" }
        let result = try await SwiftToolDispatcher(dataRoot: securityCenter.dataRoot, allowProcessGlobalTools: false)
            .tableChange(verb: verb, input: input, by: by)
        if by == "owner", case .int(let version)? = result.objectValue?["version"] {
            AbilityStore(dataRoot: securityCenter.dataRoot).signal("table.changed", ["ref": .string(MakeStudio.tableRef), "version": .int(version)])
        }
        if let crossedItem = result.objectValue?["crossed_item"]?.stringValue {
            guard let perform = execution.perform else { return Self.failure("door_unavailable", "The Desk dispatcher is unavailable.") }
            let tableVersion = try MakeStudio(dataRoot: securityCenter.dataRoot).readMeta(MakeStudio.tableRef)?.versions.last?.n ?? 0
            let close: [String: JSONValue] = ["action": .string("desk.close"), "args": .object([
                "handle": .string(crossedItem), "reason": .string("Crossed off on the table")])]
            var hand = turn
            if let act = turn.personAct, case .tap = act.by {
                hand = turn.with(\.personAct, PersonAct(by: act.by, tool: "app", input: close))
            }
            let result = try await perform("app", close, hand, execution)
            guard case .object(var closed) = result else { return result }
            closed["table_change"] = .string("no_change")
            closed["version"] = .int(Int64(tableVersion))
            return .object(closed)
        }
        return result
    }

    @MainActor
    func runAgentJob(input: [String: JSONValue], surface: String, turn: Turn) async -> JSONValue {
        let root = agentJobs.dataRoot
        let origin = SecurityOriginContext.currentTurn(turn: turn, surface: surface)
        let ceiling = await SwiftNativeSecurityCenter(dataRoot: root).drivenAgentLaunchPermission(origin: origin, turn: turn)
        // A line of the agent's carries this turn's limits: the peers steering it and its file access, so nothing reaches the agent's hands wider through a
        // line.
        let steering = PeerDataTaint.carried(turn: turn, surface: surface)
        let limits = (peers: steering.sources, elevated: steering.elevated, fileAccess: turn.fileAccessCeiling)
        return await AgentJobs.commission(input.filter { !$0.key.hasPrefix("__") }, session: turn.verifiedSessionID ?? input["__session_id"]?.scalarText,
            surface: surface, ceiling: ceiling, limits: limits, origin: origin, service: agentJobs, register: Self.jobRegistrar(dataRoot: root))
    }

    /// The image_generate receipt's rule, generalized: only paths the native stem verified inside the job's folder reach this, and only the stem supplies
    /// their provenance; neither the organ's JSON nor a part can. The brief is what was asked, as a generation's prompt is.
    public static func jobRegistrar(dataRoot: URL) -> AgentJobRegistrar {
        { file, provenance in
            let added = try MakeStudio(dataRoot: dataRoot).add(file, prompt: String(provenance.brief.prefix(4000)),
                madeBy: provenance.madeBy, jobID: provenance.job, peerID: provenance.peerID)
            return (added.ref, added.version.n)
        }
    }

    static func makeFileType(_ content: String) -> String {
        let head = content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).lowercased()
        if head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg")) { return "svg" }
        if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") { return "html" }
        if (head.hasPrefix("{") || head.hasPrefix("[")), (try? JSONSerialization.jsonObject(with: Data(content.utf8))) != nil { return "json" }
        return "md"
    }

    @MainActor
    func runReplyAttach(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let path = input["path"]?.trimmedString
        let image = input["image"]?.trimmedString
        guard let choices = turn.replyChoices else {
            return Self.failure("no_reply", "Only a turn answering a conversation has a reply to attach to. Nothing was attached.")
        }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let file: URL
        switch (path, image) {
        case (let path?, nil):
            guard !turn.untrustedSteering else { return Self.unverifiedReplyImage() }
            switch await SwiftNativeSecurityCenter.fencedAttachment(path, dataRoot: root, turn: turn) {
            case .failure(let refusal): return Self.failure(refusal.reason, refusal.detail)
            case .success(let admitted):
                guard let type = ChatGeneratedImageArtifacts.imageMimeType(for: admitted) else {
                    return Self.failure("not_an_image", """
                        \(admitted.lastPathComponent) is not an image a reply carries: jpg, png, gif, webp, bmp or heic. Nothing was attached.
                        """)
                }
                do {
                    let handle = try FileSystemActions.openRegularReadHandle(admitted)
                    defer { try? handle.close() }
                    file = try ChatGeneratedImageArtifacts.saveReplyImage(try handle.readToEnd() ?? Data(), mediaType: type, dataRoot: root)
                } catch {
                    return Self.failure("image_save_failed", "Could not keep the chosen image: \(error.localizedDescription) Nothing was attached.")
                }
            }
        case (nil, let image?):
            guard case .image(let type, let base64, _, _)? = turn.execution?.replyImage(image),
                  let bytes = Data(base64Encoded: base64) else {
                return Self.failure("image_unavailable", "Pass an image ID from this turn's latest eight images or a file path. Nothing was attached.")
            }
            do {
                file = try ChatGeneratedImageArtifacts.saveReplyImage(bytes, mediaType: type, dataRoot: root)
            } catch {
                return Self.failure("image_save_failed", "Could not save the reply image: \(error.localizedDescription)")
            }
        default:
            return Self.failure("invalid_input", "Pass one image ID from this turn or one image file path.")
        }
        guard ChatGeneratedImageArtifacts.attachment(file) != nil else {
            return Self.failure("not_an_image", """
                \(file.lastPathComponent) is not an image a reply carries: jpg, png, gif, webp, bmp or heic. Nothing was attached.
                """)
        }
        choices.choose(file.path, fromTurnImage: image != nil)
        return .object(["status": .string("ok"), "effects": .string("none"), "attached": .string(file.path),
                        "detail": .string("Attached; it goes with this reply.")])
    }

    private static func unverifiedReplyImage() -> JSONValue {
        failure("reply_image_scope", "This turn may attach only an image ID from this turn while an untrusted peer steers it. Nothing was attached.")
    }
}
