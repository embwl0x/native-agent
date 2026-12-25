import MacNerves
import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore

// Blueprint: | `AppToolExecutor+Make.swift` | `AppToolExecutor`; Make's reads (with what the user said of a piece), finds, adds (with the files a version came from and what was said to have changed), removals and exports, each held to the version this turn stands on, a pane kept as a piece, and the changes to one part of a piece |

extension AppToolExecutor {
    @MainActor
    func readMake(ref: String?, offset: Int = 0, partsFrom: Int = 0, turn: Turn) async -> JSONValue {
        let studio = MakeStudio(dataRoot: securityCenter.dataRoot)
        do {
            return try await Task.detached(priority: .userInitiated) {
                guard let ref else { return try studio.shelfPage(offset: offset) }
                let found = try (ref.isEmpty ? studio.newestMeta() : studio.readMeta(ref))
                if let found, let newest = found.versions.last { turn.seePiece(found.ref, version: newest.n) }
                guard let meta = found else {
                    return Self.failure("unknown_ref", ref.isEmpty ? "Nothing is in Make yet." : "No Make ref is called \(ref).",
                        extra: ["try_instead": .object(["page": .string("make")]), "remedy": .object(["kind": .string("correct_route"),
                            "instruction": .string("Read Make's shelf to choose a retained ref."),
                            "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("make")])])])])
                }
                return try studio.receipt(meta, partsFrom: partsFrom, said: await studio.told(meta).map(\.line))
            }.value
        } catch {
            return Self.ownedFailure(error, code: "make_unreadable", owner: studio.root.path,
                instruction: "Repair the named Make metadata or storage error, then read the shelf again; no empty shelf was established.",
                next: ["page": .string("make")], effects: .none)
        }
    }

    private func findMake(_ input: [String: JSONValue], reach: Reach) async -> JSONValue {
        func moment(_ key: String) -> Result<Date?, SenseFailure> {
            guard let said = input[key]?.scalarText?.trimmedNonEmpty else { return .success(nil) }
            if let window = NativeTimestampFormat.dateWordWindow(said) { return .success(key == "since" ? window.start : window.end) }
            if let day = NativeTimestampFormat.parseCalendarDay(said) {
                return .success(key == "since" ? day : Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day)
            }
            if let instant = NativeTimestampFormat.parseISO8601(said) { return .success(instant) }
            return .failure(SenseFailure(code: "invalid_input", message: "\(key) is a day such as 2026-12-22, today or yesterday, or an ISO time."))
        }
        let kind = input["kind"]?.scalarText?.trimmedNonEmpty?.lowercased()
        if let kind, !MakeStudio.kinds.contains(kind) {
            return Self.failure("invalid_input", "kind is one of \(MakeStudio.kinds.joined(separator: ", ")).")
        }
        let studio = MakeStudio(dataRoot: securityCenter.dataRoot), words = input["find"]?.scalarText ?? ""
        let most = min(reach.rows(nil, usual: MakeStudio.matchesShown, most: MakeStudio.matchesShown), reach.room / 1_024)
        do {
            let since = try moment("since").get(), until = try moment("until").get()
            return try await Task.detached(priority: .userInitiated) { try studio.find(words, kind: kind, since: since, until: until, most: most) }.value
        } catch let refusal as SenseFailure {
            return Self.failure(refusal.code, refusal.message)
        } catch {
            return Self.ownedFailure(error, code: "make_unreadable", owner: studio.root.path,
                instruction: "Repair the named Make storage error, then look again; nothing was established about what Make holds.",
                next: ["page": .string("make")], effects: .none)
        }
    }

    static func basis(_ input: [String: JSONValue], ref: String, turn: Turn) -> MakeStudio.Basis? {
        if let of = [input["of"], input["version"]].compactMap(\.self).first(where: { $0 != .null }) { return of.scalarText.flatMap { Int($0) }.map(MakeStudio.Basis.version) }
        let handed = [turn.rows.inHand, turn.rows.hiddenInput?.inHand].compactMap { $0?.madePiece }.first { $0.reference == ref }
        return (turn.seenPiece(ref) ?? handed.flatMap { Int($0.version) }).map(MakeStudio.Basis.version) ?? .unread
    }

    static func coming(_ input: [String: JSONValue], of file: URL, at home: URL?, root: URL, turn: Turn) async -> Result<MakeStudio.Coming, SecurityCenter.AttachmentRefusal> {
        let paths = input["from"]?.arrayValue?.compactMap(\.trimmedString) ?? input["from"]?.trimmedString.map { [$0] } ?? []
        var sources: [URL] = []
        for path in paths {
            let named = (path.hasPrefix("piece:") ? path.dropFirst(6) : path[...]).split(separator: "@").first.map(String.init) ?? ""
            if MakeStudio.isRef(named), let piece = try? MakeStudio(dataRoot: root).pointed(path) {
                sources.append(piece.file)
                continue
            }
            switch await SecurityCenter.fencedAttachment(path, dataRoot: root, turn: turn) {
            case .success(let found): sources.append(found)
            case .failure(let refusal): return .failure(refusal)
            }
        }
        for picture in MakeStudio.beside(file, at: home) {
            if case .success(let found) = await SecurityCenter.fencedAttachment(picture.path, dataRoot: root, turn: turn) { sources.append(found) }
        }
        return .success(.init(sources: sources, changed: input["changed"]?.trimmedString.map { String($0.prefix(600)) }))
    }

    @concurrent static func whole(_ file: URL, inItsFolder: Bool = true, root: URL, turn: Turn) async throws -> MakePage.Whole {
        try await MakePage.whole(file, inItsFolder: inItsFolder) { beside in
            switch await SecurityCenter.fencedAttachment(beside.path, dataRoot: root, turn: turn) {
            case .success: nil
            case .failure(let refusal): refusal.detail
            }
        }
    }

    static func leftBehind(_ left: [String]) -> (named: [String], words: String)? {
        guard !left.isEmpty else { return nil }
        return (Array(left.prefix(20)), "I left out \(left.count). See left_out" + (left.count > 20 ? " for the first 20." : "."))
    }

    static func refused(_ refusal: MakeStudio.Refusal, ref: String) -> JSONValue {
        var extra: [String: JSONValue] = ["remedy": .object(["kind": .string("inspect"),
            "instruction": .string(refusal.newest == nil ? "Read Make's shelf before choosing a destination; omit ref only for a new piece."
                : "Read the version that stands, lay your change over it, and pass of with its number."),
            "next_call": .object(["tool": .string("app"), "input": .object(refusal.newest == nil || ref.isEmpty ? ["page": .string("make")]
                : ["page": .string("make"), "item": .string(ref)])])])]
        if let newest = refusal.newest { extra["newest_version"] = .int(Int64(newest)) }
        return failure(refusal.reason, refusal.message, extra: extra)
    }

    func runMake(verb: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
        let root = securityCenter.dataRoot
        let studio = MakeStudio(dataRoot: root)
        var ref = input["ref"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if verb == "read" {
            if let address = input["evidence"]?.stringValue {
                return await Self.readEvidence(address, input: input, studio: studio, turn: turn, execution: execution)
            }
            let looks = ["find", "kind", "since", "until"].contains { input[$0]?.scalarText?.trimmedNonEmpty != nil }
            if looks { return await findMake(input, reach: turn.reach) }
            return await readMake(ref: ref, partsFrom: input["from"]?.integerValue.map { Int(clamping: $0) } ?? 0, turn: turn)
        }
        if verb == "export" {
            do {
                let asked = input["version"]?.integerValue.map { Int(clamping: $0) }
                let chosen = asked == nil ? try await Self.chosen(ref, dataRoot: root, turn: turn) : nil
                let left = try await ToolDispatcher(dataRoot: root, allowProcessGlobalTools: false)
                    .pieceLeaves(ref, version: asked ?? chosen?.version, format: input["format"]?.scalarText?.trimmedNonEmpty)
                studio.landed(ref, version: left.version, .savedOut)
                let behind = Self.leftBehind(left.left)
                let detail = [left.note ?? "Written.", chosen?.words, behind?.words].compactMap(\.self).joined(separator: " ")
                var piece = StudioPiece(ref: ref, version: left.version, path: left.file.path, detail: detail)
                piece.leftOut = behind?.named
                return try piece.answer(status: "ok")
            } catch let refusal as MakeStudio.Refusal { return Self.failure(refusal.reason, refusal.message) }
            catch {
                return Self.ownedFailure(error, code: "make_export_failed", owner: studio.root.path,
                    instruction: "Read the piece, then export it again; nothing left Make.",
                    next: ["page": .string("make"), "item": .string(ref)], effects: .none)
            }
        }
        guard var basis = Self.basis(input, ref: ref, turn: turn) else {
            return Self.failure("invalid_input", "of is the number of the version you worked from. Nothing was changed.")
        }
        if verb == "remove" {
            if case .tap? = turn.personAct?.by, turn.personAct?.input["action"] == .string("make.remove") { basis = .anew }
            do {
                let (piece, moved) = try studio.remove(ref, basis: basis)
                var receipt: [String: JSONValue] = ["changed": .bool(true)]
                receipt["trash_path"] = moved.path.map(JSONValue.string)
                receipt["trash_identity"] = moved.identity.map(JSONValue.string)
                return try piece.answer(status: "ok", receipt)
            } catch let refusal as MakeStudio.Refusal {
                return Self.refused(refusal, ref: ref)
            } catch {
                return Self.ownedFailure(error, code: "make_remove_failed", owner: studio.root.path,
                    instruction: "Read Make's shelf to see whether the piece is still there before removing it again.",
                    next: ["page": .string("make")], effects: .unknown)
            }
        }
        if input["checked"] != nil, input["pane"] != nil {
            return Self.failure("invalid_input", "I can keep checks with a file or content. A live pane has no fixed version to check.")
        }
        if let pane = input["pane"]?.scalarText?.trimmedNonEmpty { return await keepInMake(pane, input: input, turn: turn) }
        guard ref != MakeStudio.tableRef else {
            return Self.failure("table_actions_required", "Change the table with piece.put, piece.cross or piece.remove. Nothing was written.")
        }
        let path = input["path"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var file: URL
        var making: MakeStudio.Making?
        let candidate = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        var written: URL?
        defer { if let written { try? FileManager.default.removeItem(at: written.deletingLastPathComponent()) } }
        if path.isEmpty {
            guard case .string(let content)? = input["content"], !content.isEmpty else {
                return Self.failure("invalid_input", "Pass path (a file to add) or content (the words to save). New pieces with content need a file name in name.")
            }
            guard content.utf8.count <= (turn.personEdit == nil ? MakePreviewFace.wordsLimit : SheetTable.readLimit) else {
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
                    return Self.failure("invalid_input", "Give a visible file name such as board or board.html. Make infers a missing extension from content. Omit name to keep an existing ref's file type.")
                }
            }
            if let refusal = MakeStudio.wordsRefusal(name) { return Self.failure(refusal.reason, refusal.message) }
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
        } else if let made = turn.makeRegistration?.generated[candidate.path],
           (try? candidate.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
           !connectorPathIsSensitiveData(candidate, dataRoot: root, turn: turn) {
            file = candidate
            making = made
            basis = .anew
        } else {
            switch await SecurityCenter.fencedAttachment(path, dataRoot: root, turn: turn) {
            case .success(let found): file = found
            case .failure(let refusal): return Self.failure(refusal.reason, refusal.detail)
            }
        }
        var coming: MakeStudio.Coming
        switch await Self.coming(input, of: file, at: written == nil ? file : nil, root: root, turn: turn) {
        case .success(let named): coming = named
        case .failure(let refusal): return Self.failure(refusal.reason, refusal.detail)
        }
        var continues = false
        var page: MakePage.Whole?
        defer { if let page, page.staged { try? FileManager.default.removeItem(at: page.file.deletingLastPathComponent()) } }
        do {
            if written == nil, turn.personEdit == nil {
                coming.origin = file
                if ref.isEmpty, let stands = try studio.next(after: file, type: MakeStudio.fileType(file)) {
                    (ref, continues) = (stands, true)
                    if making == nil { basis = Self.basis(input, ref: ref, turn: turn) ?? .unread }
                }
            }
            if turn.personEdit == nil, making == nil {
                let whole = try await Self.whole(file, inItsFolder: written == nil, root: root, turn: turn)
                page = whole
                file = whole.file
            }
            if let selection = input["checked"] {
                do { coming.evidence = try Self.selectedEvidence(selection, surface: surface, turn: turn) }
                catch { return Self.failure("invalid_evidence", error.localizedDescription) }
            }
            let added = try studio.add(file, ref: ref.isEmpty ? nil : ref,
                prompt: input["prompt"]?.scalarText, model: input["model"]?.scalarText, personEdit: turn.personEdit, making: making, coming: coming,
                reason: Self.reason(input["for"], turn: turn, newPiece: ref.isEmpty), basis: basis, keeping: await DeskStore(dataRoot: root).chosenVersions())
            turn.seePiece(added.ref, version: added.version.n)
            if added.appended, added.version.personEditOf != nil {
                AbilityStore(dataRoot: root).signal("make.changed", ["ref": .string(added.ref), "version": .int(Int64(added.version.n))])
            }
            var answer = PieceAdded(ref: added.ref, version: added.version.n, path: studio.url(added.ref, added.version).path)
            if ref.isEmpty, turn.personEdit == nil {
                let said = [input["name"], input["prompt"], input["for"]].compactMap { $0?.scalarText } + [added.version.filename ?? ""]
                let near = studio.nearest(to: said.joined(separator: " "), type: MakeStudio.fileType(file), except: added.ref)
                if !near.isEmpty { answer.earlierLikeThis = near }
            }
            if continues { answer.continues = "I made this at the same path before, so it is the next version of that piece." }
            if let behind = Self.leftBehind((page?.left ?? []) + (await studio.picturesMissing(added.ref, added.version))) {
                (answer.leftOut, answer.detail) = (behind.named, behind.words)
            }
            return try answer.answer(status: "ok")
        } catch let refusal as MakeStudio.Refusal {
            return Self.refused(refusal, ref: ref)
        } catch {
            return Self.ownedFailure(error, code: "make_add_failed", owner: studio.root.path,
                instruction: "Read Make's retained versions and resolve the reported storage error before adding another copy; this add was not verified.",
                next: ref.isEmpty ? ["page": .string("make")] : ["page": .string("make"), "item": .string(ref)], effects: .unknown)
        }
    }

    private func keepInMake(_ pane: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        if let other = ["path", "content", "ref", "name"].first(where: { input[$0]?.scalarText?.trimmedNonEmpty != nil }) {
            return Self.failure("invalid_input", "pane keeps what is open in the conversation, so it takes no \(other). Nothing was added.")
        }
        let session = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        do {
            let kept = try await NativeAgentEngine.forRoot(securityCenter.dataRoot).panes
                .keepPane(session: session.isEmpty ? turn.session ?? "" : session, id: pane, reason: Self.reason(input["for"], turn: turn))
            var answer = PieceAdded(ref: kept.ref)
            answer.detail = kept.words + " piece.put {ref:\"\(kept.ref)\", id, value} changes one row or setting of it."
            return try answer.answer(status: "ok")
        } catch {
            let refused = ConversationPanes.refusal(error).failure
            return Self.failure(refused.code, refused.message)
        }
    }

    static func reason(_ said: JSONValue?, turn: Turn, newPiece: Bool = true) -> MakeStudio.Reason? {
        guard turn.personEdit == nil else { return nil }
        var reason = MakeStudio.Reason(item: newPiece ? WorkConversation.handle(turn.verifiedSessionID) : nil, conversation: turn.verifiedSessionID)
        guard let said = said?.scalarText?.trimmedNonEmpty else { return reason }
        if said.hasPrefix("desk_") { reason.item = said }
        else if NativeTimestampFormat.parseCalendarDay(said) != nil { reason.day = said }
        else { reason.words = String(said.prefix(400)) }
        return reason
    }

    @concurrent func runPiece(verb: String, input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let by: String
        if case .tap? = turn.personAct?.by { by = "owner" } else { by = "agent" }
        let result = try await ToolDispatcher(dataRoot: securityCenter.dataRoot, allowProcessGlobalTools: false)
            .pieceChange(verb: verb, input: input, by: by)
        if by == "owner", case .int(let version)? = result.objectValue?["version"] {
            let ref = result.objectValue?["ref"]?.stringValue ?? MakeStudio.tableRef
            AbilityStore(dataRoot: securityCenter.dataRoot).signal(ref == MakeStudio.tableRef ? "table.changed" : "make.changed",
                ["ref": .string(ref), "version": .int(version)])
        }
        if case .int(let version)? = result.objectValue?["version"], let ref = result.objectValue?["ref"]?.stringValue, turn.seenPiece(ref) == Int(version) - 1 {
            turn.seePiece(ref, version: Int(version))
        }
        if let crossedItem = result.objectValue?["crossed_item"]?.stringValue {
            guard let perform = execution.perform else { return Self.failure("door_unavailable", "The Desk dispatcher is unavailable.") }
            let tableVersion = try MakeStudio(dataRoot: securityCenter.dataRoot).readMeta(MakeStudio.tableRef)?.versions.last?.n ?? 0
            var args: [String: JSONValue] = ["handle": .string(crossedItem), "reason": .string("Crossed off on the table")]
            args["expected_updated_at"] = result.objectValue?["expected_updated_at"]
            let close: [String: JSONValue] = ["action": .string("desk.close"), "args": .object(args)]
            var hand = turn
            if let act = turn.personAct, case .tap = act.by {
                hand = turn.with(\.personAct, PersonAct(by: act.by, tool: "app", input: close))
            }
            let result = try await perform("app", close, hand, execution)
            guard case .object(let closed) = result, ChatToolOutcome.outputLooksSuccessful(result) else { return result }
            return try PieceChange(ref: MakeStudio.tableRef, id: input["id"]?.scalarText ?? "", version: tableVersion,
                detail: closed["detail"]?.stringValue ?? "Crossed off on the table: \(crossedItem) is closed.").answer(status: nil, closed)
        }
        return result
    }

    @MainActor
    func runAgentJob(input: [String: JSONValue], surface: String, turn: Turn) async throws -> JSONValue {
        if input["codex_thread"] != nil, turn.untrustedSteering {
            return AgentJobs.refused("untrusted_steering", "Only a trusted turn can resume a saved Codex chat.", path: "codex_thread")
        }
        let root = agentJobs.dataRoot
        let origin = SecurityOriginContext.currentTurn(turn: turn, surface: surface)
        let ceiling = await SecurityCenter(dataRoot: root).drivenAgentLaunchPermission(origin: origin, turn: turn)
        let steering = PeerDataTaint.carried(turn: turn, surface: surface)
        let limits = (peers: steering.sources, elevated: steering.elevated, fileAccess: turn.fileAccessCeiling)
        return try await AgentJobs.commission(input.filter { !$0.key.hasPrefix("__") }, session: turn.verifiedSessionID ?? input["__session_id"]?.scalarText,
            surface: surface, ceiling: ceiling, limits: limits, origin: origin, verified: turn.verifiedSessionID, turn: turn, service: agentJobs,
            register: Self.jobRegistrar(dataRoot: root))
    }

    public static func jobRegistrar(dataRoot: URL) -> AgentJobRegistrar {
        { file, provenance in
            let studio = MakeStudio(dataRoot: dataRoot), folder = file.deletingLastPathComponent()
            let page = try await MakePage.whole(file) { beside in
                let found = beside.resolvingSymlinksInPath()
                guard SecurityCenter.isSelfOrAncestor(root: folder.resolvingSymlinksInPath(), of: found) else { return "it is outside the page's own folder" }
                return connectorPathIsSensitiveData(found, dataRoot: dataRoot, turn: nil) ? "it is a private file" : nil
            }
            defer { if page.staged { try? FileManager.default.removeItem(at: page.file.deletingLastPathComponent()) } }
            if let made = try provenance.registered(page.file, in: studio) { return made }
            let added = try studio.add(page.file, prompt: String(provenance.brief.prefix(4000)),
                madeBy: provenance.madeBy, jobID: provenance.job, peerID: provenance.peerID, coming: .init(origin: file), keeping: [:])
            return (added.ref, added.version.n)
        }
    }

    static func makeFileType(_ content: String) -> String {
        let head = content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).lowercased()
        if head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg")) { return "svg" }
        if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") { return "html" }
        if head.hasPrefix("{"), let board = try? BoardDocument(content) {
            return !board.elements.isEmpty && board.elements.allSatisfy { Reel.partTypes.contains($0.type) } ? Reel.type : BoardDocument.type
        }
        if (head.hasPrefix("{") || head.hasPrefix("[")), (try? JSONSerialization.jsonObject(with: Data(content.utf8))) != nil { return "json" }
        return "md"
    }
}
