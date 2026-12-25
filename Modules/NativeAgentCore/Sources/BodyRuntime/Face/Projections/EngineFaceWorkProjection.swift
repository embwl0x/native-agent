import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `EngineFaceWorkProjection.swift` | Finished Desk details, the Make shelf with each piece under its one name (read again before a piece is opened, `prepareMake`, a failed reading said by the shelf itself), one version's grants (watched, or answered once for a small picture), which piece and version a shown file is (`findMade`) and posted again only when its file changed, and version-bound Sense presentations from body owners |

enum EngineFaceWorkProjection {
    @concurrent static func prepareWorkPane(_ pane: WorkPaneSnapshot, engine: NativeAgentEngine) async throws {
        guard pane.isVisible else { return }
        await engine.senses.refresh()
        let sense = await MainActor.run {
            senseFace(engine.senses.interactiveView, revision: engine.senses.interactiveRevision,
                loaded: engine.senses.presentationLoaded, issue: engine.senses.presentationIssue)
        }
        await engine.face.post(sense, at: .senseView)
        guard pane.tab == "make" else { return }
        try await engine.make.prepareCapture()
        let shelf = await MainActor.run { shelfFace(engine.make) }
        await engine.face.post(shelf, at: .makeShelf)
        guard let reference = pane.reference else { return }
        if let issue = shelf.incomplete?[reference] { throw issue }
        guard MakeStudio.isRef(reference), let version = (pane.version == nil ? shelf.versions : shelf.all).last(where: {
            $0.reference == reference && (pane.version == nil || $0.version == pane.version)
        }) else {
            throw failure("make_reference_unavailable", "I can’t find that version in Make. Choose another version.")
        }
        _ = await preview(reference, version: version.version, studio: MakeStudio(dataRoot: engine.dataRoot), engine: engine)
    }

    @concurrent static func prepareMake(engine: NativeAgentEngine) async throws {
        _ = try? await engine.make.readAgain()
        try Task.checkCancellation()
        let shelf = await MainActor.run { shelfFace(engine.make) }
        await engine.face.post(shelf, at: .makeShelf)
    }

    @concurrent static func prepareDiagnostics(engine: NativeAgentEngine) async {
        _ = await engine.desk.loadPage()
        let input = await MainActor.run { (engine.desk.page, engine.desk.liveUpdateError) }
        await engine.face.post(diagnostics(input.0, issue: input.1), at: .deskDiagnostics)
    }

    @concurrent static func observe(_ key: FaceKey, engine: NativeAgentEngine) async {
        switch key {
        case .deskDiagnostics, .workDetail:
            _ = await engine.desk.loadPage()
            await EngineFaceProjection.watch(read: { (engine.desk.page, engine.desk.liveUpdateError) }) { page, issue in
                guard !Task.isCancelled else { return }
                if key == .deskDiagnostics {
                    await engine.face.post(diagnostics(page, issue: issue), at: key)
                } else if case .workDetail(let kind, let id) = key {
                    await engine.face.post(detail(page, kind: kind, id: id, issue: issue), at: key)
                }
            }
        case .makeShelf:
            await engine.make.start()
            await EngineFaceProjection.watch(read: { shelfFace(engine.make) }) { shelf in
                guard !Task.isCancelled else { return }
                await engine.face.post(shelf, at: key)
            }
        case .makePreview(let reference, let version):
            if reference == BoardDocument.tableRef, version == "0" {
                await engine.face.post(MakePreviewFace(reference: reference, version: version, kind: BoardDocument.type,
                    text: BoardDocument().text, resources: [], revision: version, state: .ready), at: key)
                return
            }
            let studio = MakeStudio(dataRoot: engine.dataRoot)
            guard MakeStudio.isRef(reference), let number = Int(version), number > 0, String(number) == version else {
                await engine.face.post(previewFailure(reference, version, cause: "Choose an item and version in Make."), at: key)
                return
            }
            await observePreview(reference, version: version, studio: studio, engine: engine)
        case .senseView:
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await engine.senses.observe(dataRoot: engine.dataRoot) }
                await EngineFaceProjection.watch(read: {
                    (engine.senses.interactiveView, engine.senses.interactiveRevision,
                     engine.senses.presentationLoaded, engine.senses.presentationIssue)
                }) { view, revision, loaded, issue in
                    guard !Task.isCancelled else { return }
                    await engine.face.post(senseFace(view, revision: revision, loaded: loaded, issue: issue), at: key)
                }
                group.cancelAll()
            }
        default: break
        }
    }

    @MainActor static func senseEvent(_ identity: String, revision: String, event: PartFace.Value,
        engine: NativeAgentEngine) async throws -> FaceActReply {
        await engine.senses.refresh()
        if let issue = engine.senses.presentationIssue { throw failure("sense_registry_unavailable", issue) }
        guard let view = engine.senses.interactiveView, view.senseID == identity, engine.senses.interactiveRevision == revision else {
            throw failure("sense_view_changed", "This view changed or closed. Open it again to continue.")
        }
        try Task.checkCancellation()
        let issue = await SensesHub.shared.receiveViewEvent(JSONValue(event), presentation: view, revision: revision)
        await engine.senses.refresh()
        if let issue {
            throw WireFailure(code: "sense_event_unconfirmed", message: "The Sense event did not complete.",
                cause: NativeAppSecretRedactor.redactText(issue), effects: .unknown)
        }
        return .acknowledged
    }

    private static func diagnostics(_ page: DeskPageSnapshot, issue: String?) -> DeskDiagnosticsFace {
        guard let board = page.board else { return DeskDiagnosticsFace(rows: [], state: .waiting(on: "Desk")) }
        let records = board.items.map {
            "\($0.alias)  \($0.handle)  \($0.kind.rawValue)  \($0.status.rawValue)  \($0.origin.rawValue)  \($0.project)  —  \($0.title)"
        }.joined(separator: "\n")
        let projection = board.deskState.map { DeskPage.render($0) } ?? ""
        return DeskDiagnosticsFace(rows: [row("projection", "The agent's view", projection),
            row("records", "All items (debug — raw records with numbers)", records)],
            state: state(board.deskError ?? issue, loaded: true, owner: "Desk"))
    }

    private static func detail(_ page: DeskPageSnapshot, kind: String, id: String, issue: String?) -> WorkDetailFace {
        var result = WorkDetailFace(kind: kind, id: id, title: nil, status: nil, location: nil, text: nil, sourceDate: nil,
            state: .waiting(on: "work detail"))
        guard let board = page.board else { return result }
        do {
            let work: WorkOverviewRow
            switch kind {
            case "desk":
                if let issue = board.deskError { throw failure("desk_unavailable", issue) }
                guard let item = board.items.first(where: { $0.handle == id }) else {
                    throw failure("desk_item_missing", "I can’t find this on the Desk.")
                }
                work = board.onUser.contains(id) ? WorkOverviewRead.row(waiting: item)
                    : WorkOverviewRead.row(for: item, evidence: DeskMovementPresentation.evidence(
                        board.agentJobs.items, on: board.deskState)[item.handle], now: page.now)
                result.text = work.detail + (MobileDeskProjectionBounds.isClipped(work.detail) ? "\n\nThis reading copy is cut off." : "")
            case "execution":
                if let issue = board.agentJobs.unavailableReason { throw failure("work_jobs_unavailable", issue) }
                guard let job = board.agentJobs.items.first(where: { $0.id == id }) else {
                    throw failure("work_job_missing", "I can’t find this work.")
                }
                work = WorkOverviewRead.row(for: job)
                result.text = [WorkOverviewRead.question(of: job).map { "Asking: " + $0 }, WorkOverviewRead.text(for: job)].compactMap { $0 }.joined(separator: "\n\n")
            case "approval":
                guard let approval = try board.waiting.approvals.get().first(where: { $0.id == id }) else {
                    throw failure("approval_missing", "I can’t find this approval.")
                }
                result.title = approval.title
                result.status = approval.status
                result.state = state(issue, loaded: true, owner: "Desk")
                return redacted(result)
            case "inbox":
                guard let item = try board.waiting.inbox.get().first(where: { $0.id == id }) else {
                    throw failure("inbox_item_missing", "I can’t find this in the Inbox.")
                }
                result.title = item.title
                result.state = state(issue, loaded: true, owner: "Desk")
                return redacted(result)
            default: throw failure("work_kind_unknown", "I can’t show details for this kind of work.")
            }
            result.title = work.title
            result.status = work.stateLabel(at: page.now)
            result.location = work.location
            result.sourceDate = NativeTimestampFormat.parseISO8601(work.updatedAt)
            result.state = state(issue, loaded: true, owner: "Desk")
        } catch {
            result.state = .unavailable(failure("work_detail_unavailable", error.localizedDescription))
        }
        return redacted(result)
    }

    @concurrent private static func observePreview(_ reference: String, version: String, studio: MakeStudio, engine: NativeAgentEngine) async {
        var (file, standing) = await preview(reference, version: version, studio: studio, engine: engine)
        let folder = studio.folder(reference)
        let key = FaceKey.makePreview(reference: reference, version: version)
        while !Task.isCancelled {
            var paths = [folder, folder.appendingPathComponent("meta.json")]
            if let file { paths += [file] + studio.takeFolders(of: file) }
            let events = FileChangeEvents(paths: paths, emitInitial: true)
            let rearm = await withTaskCancellationHandler {
                guard await events.waitUntilArmed(), !Task.isCancelled else {
                    if !Task.isCancelled {
                        await engine.face.post(previewFailure(reference, version, cause: "I couldn’t start watching this preview for changes. Reopen it to try again."), at: key)
                    }
                    return false
                }
                for await _ in events.stream {
                    guard !Task.isCancelled else { return false }
                    let selected = await preview(reference, version: version, studio: studio, engine: engine, standing: standing)
                    standing = selected.revision
                    if let now = selected.file, now != file { file = now; return true }
                }
                if !Task.isCancelled {
                    await engine.face.post(previewFailure(reference, version, cause: "I can’t see new changes to this preview. Reopen it to update it."), at: key)
                }
                return false
            } onCancel: { events.cancel() }
            events.cancel()
            guard rearm else { return }
        }
    }

    @concurrent private static func preview(_ reference: String, version: String, studio: MakeStudio, engine: NativeAgentEngine,
                                            standing: String? = nil) async -> (file: URL?, revision: String?) {
        let key = FaceKey.makePreview(reference: reference, version: version)
        var file: URL?, revision: String?
        do {
            let selected = try made(reference, version: version, studio: studio)
            file = selected
            var preview = try read(reference, version: version, file: selected, studio: studio)
            if preview.type == BoardDocument.viewType { preview.page = try await engine.panes.stand(reference, version: Int(version)) }
            try Task.checkCancellation()
            revision = preview.revision
            if revision != standing { await engine.face.post(preview, at: key) }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { await engine.face.post(previewFailure(reference, version, cause: error.localizedDescription), at: key) }
        }
        return (file, revision)
    }

    @concurrent static func readMake(_ reference: String, version: String, engine: NativeAgentEngine) async throws -> FaceActReply {
        let studio = MakeStudio(dataRoot: engine.dataRoot)
        return .make(try read(reference, version: version, file: try made(reference, version: version, studio: studio), studio: studio))
    }

    @concurrent static func readMark(_ source: InHand, session: String, engine: NativeAgentEngine) async throws -> FaceActReply {
        var source = source
        if source.kind == .message {
            guard let saved = try await engine.transcripts.savedMessage(source.message, in: source.session ?? session)?.metadata?.inHand,
                  saved.spot == source.spot else { throw failure("mark_missing", "I can’t find that question in our chat.") }
            source = saved
        }
        guard source.kind == .picture || source.kind == .file, !source.outside, source.spot?.rendition != nil,
              let held = await engine.told(source, in: source.session ?? session), let path = held.path else {
            throw failure("mark_missing", "I can’t open the copy you marked.")
        }
        let file = URL(fileURLWithPath: path)
        if held.page == "make", let piece = held.madePiece {
            let studio = MakeStudio(dataRoot: engine.dataRoot)
            if try made(piece.reference, version: piece.version, studio: studio).path == path {
                return .make(try read(piece.reference, version: piece.version, file: file, studio: studio))
            }
        }
        let grant = try resource(file)
        var thing = FaceResolvedAttachment(id: grant.id.uuidString, message: held.message, kind: held.kind == .picture ? "image" : "file",
                                           title: grant.name, text: nil, resource: grant, card: nil, failure: nil,
                                           made: held.made, attachment: held.attachment)
        thing.mark = held
        thing.mark?.path = nil
        thing.mark?.told = nil
        return .attachments([thing])
    }

    @concurrent static func findMade(_ file: ResourceGrant, made link: MadeVersion?, engine: NativeAgentEngine) async -> MadeVersion? {
        let studio = MakeStudio(dataRoot: engine.dataRoot)
        guard let url = try? file.resolveURL(), let place = try? studio.place(of: url, made: link) else { return nil }
        return MadeVersion(ref: place.meta.ref, version: place.version.n)
    }

    private static func made(_ reference: String, version: String, studio: MakeStudio) throws -> URL {
        guard let meta = try studio.readMeta(reference), let selected = Int(version).flatMap(meta.made) else {
            throw failure("make_version_missing", "That version isn't on my Make shelf any more.")
        }
        return studio.url(reference, selected)
    }

    private static func read(_ reference: String, version: String, file: URL, studio: MakeStudio) throws -> MakePreviewFace {
        let type = MakeStudio.fileType(file), kind = makeKind(type: type)
        var resources = [try resource(file)]
        if kind == "web" { resources.append(try resource(studio.folder(reference))) }
        let takes = MakeStudio.takes(of: file)
        let revision = try type == Reel.type ? MakeStudio.reelRevision(file, takes: takes) : InHand.Rendition.revision(of: file)
        for (address, take) in takes.sorted(by: { $0.key < $1.key }) {
            guard var grant = try? resource(take) else { continue }
            grant.name = address
            resources.append(grant)
        }
        return MakePreviewFace(reference: reference, version: version, kind: kind, type: type, text: nil, resources: resources,
            revision: revision, state: .ready)
    }

    static func makeKind(type: String) -> String {
        type == Reel.type ? Reel.type : MakeStudio.webTypes.contains(type) ? "web" : MakeStudio.imageTypes.contains(type) ? "image" : "file"
    }

    private static func called(_ source: MakeStudio.Making.Source, names: [String: String]) -> String {
        guard let ref = source.ref else { return NativeAppSecretRedactor.redactText((source.file as NSString?)?.lastPathComponent ?? "a picture") }
        return names[ref].map { name in source.version.map { name + ", version \($0)" } ?? name } ?? "a picture that is no longer in Make"
    }

    private static func settings(_ making: MakeStudio.Making) -> String? {
        let asked = [making.asked?.size, making.asked?.quality.map { $0 + " quality" }, making.asked?.format,
                     making.asked?.background.map { $0 + " background" }].compactMap { $0 }
        let came = [making.came?.size, making.came?.format].compactMap { $0 }
        let lines = [asked.isEmpty ? nil : "Asked for " + asked.joined(separator: ", ") + ".", came.isEmpty ? nil : "Came out " + came.joined(separator: ", ") + "."]
        let words = lines.compactMap { $0 }.joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    @MainActor static func shelfFace(_ shelf: MakeStudio.Shelf) -> MakeShelfFace {
        let metadata = shelf.allMetadata.filter { $0.ref != BoardDocument.tableRef }
        let names = Dictionary(uniqueKeysWithValues: metadata.map { meta in
            (meta.ref, MakeStudio.name(meta) { shelf.measure(meta.ref, $0) })
        })
        func face(_ version: MakeStudio.Version, of meta: MakeStudio.Meta) -> FaceMakeVersion {
            let measure = shelf.measure(meta.ref, version)
            let type = measure.type
            let said = (meta.said ?? []).filter { $0.version == version.n }.map { FaceMakeVersion.Said(message: $0.message, spot: $0.spot, conversation: $0.conversation) }
            return FaceMakeVersion(reference: meta.ref, version: String(version.n), title: names[meta.ref] ?? "Piece",
                date: NativeTimestampFormat.parseISO8601(version.created),
                prompt: version.prompt.map(NativeAppSecretRedactor.redactText),
                kind: BoardDocument.isBoard(type: type) ? BoardDocument.type : makeKind(type: type),
                type: type, width: measure.width, height: measure.height, seconds: measure.seconds,
                makesAgain: shelf.promptToMakeAgain(meta.ref, version) != nil,
                sources: version.making?.sources?.map { called($0, names: names) }, settings: version.making.flatMap(settings),
                changed: version.changed.map(NativeAppSecretRedactor.redactText), said: said.isEmpty ? nil : said,
                madeBy: version.kept?.map { NativeAppSecretRedactor.redactText($0.name) })
        }
        let versions = metadata.flatMap { meta in meta.versions.map { face($0, of: meta) } }
        let tries = metadata.flatMap { meta in (meta.takes ?? []).map { face($0, of: meta) } }
        let unavailable = shelf.incomplete.mapValues { failure("make_reference_unavailable", $0) }
        let issue = shelf.newest == nil ? MakeShelfFace.unread(unavailable.count) : nil
        return MakeShelfFace(versions: versions, tries: tries.isEmpty ? nil : tries, newest: shelf.newest?.ref,
            state: state(shelf.fault ?? issue, loaded: shelf.loaded, owner: "Make shelf"), incomplete: unavailable.isEmpty ? nil : unavailable)
    }

    private static func senseFace(_ view: SenseInteractiveView?, revision: String?, loaded: Bool, issue: String?) -> SenseViewFace {
        let readable = loaded && issue == nil
        return SenseViewFace(senseID: readable ? view?.senseID : nil, version: readable ? view?.version : nil,
            title: readable ? view.map { NativeAppSecretRedactor.redactText($0.title) } : nil,
            html: readable ? view.map { NativeAppSecretRedactor.redactText($0.html) } : nil,
            revision: readable ? revision : nil, resources: [], state: state(issue, loaded: loaded, owner: "Sense view"))
    }

    private static func resource(_ file: URL) throws -> ResourceGrant {
        guard try file.checkResourceIsReachable() else { throw failure("make_resource_missing", "I can’t find the file for this version in Make.") }
        return ResourceGrant(id: UUID(), name: file.lastPathComponent,
            bookmark: try file.bookmarkData(), writable: false)
    }

    private static func previewFailure(_ reference: String, _ version: String, cause: String) -> MakePreviewFace {
        MakePreviewFace(reference: reference, version: version, kind: nil, text: nil, resources: [], revision: nil,
            state: .unavailable(failure("make_preview_unavailable", cause)))
    }

    private static func redacted(_ value: WorkDetailFace) -> WorkDetailFace {
        var result = value
        result.title = result.title.map(NativeAppSecretRedactor.redactText)
        result.status = result.status.map(NativeAppSecretRedactor.redactText)
        result.location = result.location.map(NativeAppSecretRedactor.redactText)
        result.text = result.text.map(NativeAppSecretRedactor.redactText)
        return result
    }

    private static func row(_ id: String, _ title: String, _ detail: String) -> PartFace.Row {
        PartFace.Row(id: id, title: title, detail: NativeAppSecretRedactor.redactText(detail), actions: [])
    }

    private static func state(_ issue: String?, loaded: Bool, owner: String) -> FaceReadState {
        if let issue { return .unavailable(failure("work_owner_unavailable", issue)) }
        return loaded ? .ready : .waiting(on: owner)
    }

    private static func failure(_ code: String, _ cause: String) -> WireFailure {
        FaceActRouter.failure(code, NativeAppSecretRedactor.redactText(cause))
    }
}
