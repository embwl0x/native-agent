import SenseCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import ProviderRouting
import DeskCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+Pages.swift` | The pages registered on `engine.pages`: the agent's pages (the part that draws each and its owner's packet read, levers included), the stem's lever pages (their native read), the Mac's reading of one memory and of a search, the agent's own pages, and the one way a tap runs a row's call (an ask's to `asked`, one on an owner's face drawn in a view as its own page runs it, the panes told which conversations are answering and which page has come into sight) |

extension NativeAgentEngine {
    @MainActor func registerPages() async {
        let run = pageActions()
        await pages.runs(run)
        await phoneMemoryPages.runs(run)
        Task { [panes, runtime = turns.runtime] in
            await EngineFaceProjection.watch(read: { runtime.busySessions }) { busy in await panes.answering(busy) }
        }
        await pages.sees { [live, weak pages] page in
            await live.sight(page)
            if page == "providers" { await pages?.finishProviderNotice() }
        }
        await pages.shows(by: UUID()) { [live] page in await live.places(page) }
        await pages.shows(by: UUID()) { [weak deviceSync] page in page != "memories" && deviceSync?.phonesLooking.isAny == true }
        await phoneMemoryPages.shows(by: UUID()) { [weak deviceSync] _ in deviceSync?.phonesLooking.isAny == true }
        await pages.feeds { [live] page, facts in try await live.feed(page: page, facts: facts) }
        let read: PartFaces.DemandRead = { [tools] in try await tools.pageRead($0, envelope: .native("background:page-read")) }
        let document: PartFaces.Call = { [tools] in await tools.face(id: $0, input: $1, version: $2, documentRead: true) }
        await pages.reads(read, project: document)
        await phoneMemoryPages.reads(read, project: document)
        await pages.register(page: "diagnostics", contains: { [dataRoot] item in
            try await RuntimeReadouts.readRunLedger(dataRoot: dataRoot).contains { $0.id == item }
        }, body: { [weak self] item in
            guard let self else { throw CancellationError() }
            return (try await self.readDocument(subject: .run(item)), nil)
        })
        await pages.register(page: "today")
        Task { [weak self] in
            guard let self else { return }
            await today.start(engine: self)
        }
        await watch(page: "inbox", paths: [], notifications: [], sourced: inboxFaceRead())
        await pages.register(page: "inbox", contains: { $0 == Self.inboxEarlierItem || $0.hasPrefix(Self.inboxPutAwayItem) },
                             item: { [self] item, _ in try await inboxEarlierFace(item) })
        await watchTrust()
        Task { @MainActor [weak self, dataRoot] in
            await EventDeadlinePhysiology.refreshOnChanges(paths: [], notifications: [CopyKeeper.DidChange], label: "setup") {
                guard !NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) else { return }
                _ = try? await self?.faceActs.readOnboardingFace()
            }
        }
        Task { @MainActor [macIntegration] in await macIntegration.refresh() }
        desk.faceDidChange = { [weak pages, today] in
            Task {
                await pages?.changed(page: "desk")
                await today.piecesChanged(selection: true)
            }
        }
        await watch(page: "desk", part: Self.deskPart, paths: [], notifications: [AgentPeerStore.TrustDidChange.name],
              read: { try await self.deskPacket() })
        await pages.register(page: "desk", contains: { [self] item in
                                 if item.hasPrefix(Self.workItem) { return true }
                                 return try await offeredPiece(item) ? true : deskItemHandle(item) != nil
                             },
                             readingItem: { [self] item, request in
                                 if item.hasPrefix(Self.workItem) { return (try await workPieceFace(item), [:]) }
                                 if let made = try await madeFace(item) { return made }
                                 return try await deskItemFace(item, detail: request.phoneDetail == true)
                             })
        Task { [make, pages, today] in
            await EngineFaceProjection.watch(read: { (make.allMetadata, make.loaded, make.fault, make.incomplete) }) { _ in
                await pages.changed(page: "desk")
                await today.piecesChanged(selection: false)
            }
        }
        await watchSettings()
        await pages.register(page: "memories", part: "native-memories", read: {
            try await self.memory.checkPageObservation(.memories)
            return try await self.memoriesPacket()
        })
        await phoneMemoryPages.register(page: "memories", part: "native-memories", read: {
            try await self.memory.checkPageObservation(.memories)
            return try await self.memoriesPacket(surface: "ios")
        })
        await registerKeptMemories()
        await registerMemoryReading()
        let memoriesChanged: @Sendable () async -> Void = { [pages, phoneMemoryPages] in
            await pages.changed(page: "memories")
            await phoneMemoryPages.changed(page: "memories")
        }
        Task { [memory] in await memory.observePage(.memories, changed: memoriesChanged) }
        Task { [dataRoot] in
            let events = await EventDeadlinePhysiology.readEvents(paths: [dataRoot.appendingPathComponent("memory/profile.json")],
                notifications: [AgentPeerStore.TrustDidChange.name, .NSCalendarDayChanged])
            for await _ in events.stream {
                guard !Task.isCancelled else { break }
                await memoriesChanged()
            }
            await events.cancel()
        }
        watchPersonalityAvailability()
        await watch(page: "personality", part: "native-personality", paths: personalityPaths, notifications: [ChatGPTAccountModelRefresh.DidRefresh.name],
              read: { try await self.personalityPacket() })
        Task(priority: .utility) { [dataRoot] in await PlanUse.restore(dataRoot) }
        await pages.opens(page: "providers") { [dataRoot] in
            Task(priority: .utility) { await ProvidersFacade.readPlans(at: dataRoot) }
        }
        await watch(page: "providers", title: "Providers", parts: [providers.facePart(on: pages)])
        await watchConnectors()
        await CapabilitiesFace.watch(self)
        await watch(page: "diagnostics", part: "native-diagnostics", signalled: false, paths: [dataRoot.appendingPathComponent("providers")],
              notifications: [TranscriptsFacade.SessionIndexDidChange.name, BodyAwake.DidChange.name, PlanUse.DidChange.name],
              read: { [self] in try await diagnosticsPacket() })
        await watch(page: "home", part: "native-home", signalled: false, paths: [], read: homePacketRead())
        await watch(page: "bots", paths: ContactThreadReadouts.helperPaths(dataRoot), notifications: [BotRunQueue.DidChange.name, ShelfStore.DidChange.name,
            ContactThreadReadouts.HelpersDidChange.name, TranscriptsFacade.SessionIndexDidChange.name],
            read: BotsFace.reader(self))
        await pages.register(page: "bots", contains: { BotsFace.isDocument($0) }, body: BotsFace.body(self))
        await pages.register(page: "bots", contains: { BotsFace.isRun($0) }, readingItem: { [weak self] item, _ in
            guard let self else { throw CancellationError() }
            return try await BotsFace.run(item, engine: self)
        })
        await watch(page: "dreams", part: "native-dreams", paths: [dataRoot.appendingPathComponent("memory/memory.sqlite"),
            dataRoot.appendingPathComponent("memory/memory.sqlite-wal"), TrustCenter.policyURL(dataRoot: dataRoot)], read: { try await self.dreamsPacket() })
        await pages.register(page: "dreams", contains: { _ in true }, item: { [self] item, request in
            let reading = try await dreamsPresentation(item, request: request)
            return try await collectionItemFace(reading, part: "native-dreams")
        })
        await pages.register(page: "dreams", contains: { $0.hasPrefix("entry:") }, body: { [self] item in
            let text = try await collectionDocument(page: "dreams", item: item)
            return (text, try StableHash.sortedJSONSHA256(text))
        })
        await watch(page: "knowledge", part: "native-graph", paths: [TrustCenter.policyURL(dataRoot: dataRoot)], read: {
            try await self.memory.checkPageObservation(.graph)
            return try await self.graphPacket()
        })
        Task { [memory, pages] in
            await memory.observePage(.graph) { await pages.changed(page: "knowledge") }
        }
        await pages.register(page: "knowledge", contains: { _ in true }, item: { [self] item, request in
            let reading = try await graphPresentation(item, request: request)
            return try await collectionItemFace(reading, part: "native-graph")
        })
        await pages.register(page: "knowledge", contains: { $0.hasPrefix("summary:") }, body: { [self] item in
            let text = try await collectionDocument(page: "knowledge", item: item)
            return (text, try StableHash.sortedJSONSHA256(text))
        })
        await registerCognitionPages()
        Task { await pages.ownPages() }
    }

    @MainActor private func pageActions() -> PartFaces.Run {
        { [tools, weak self, weak pages, weak phoneMemoryPages] call, given in
            guard let self else { throw CancellationError() }
            let passed = try await self.panes.passed(call, given), tap = passed ?? given
            if let act = ChatTurnSteering.OwnerAct(rawValue: call.action), tap.door == "mac", tap.decided,
               let session = call.args["session"]?.stringValue, let turn = call.args["turn"]?.stringValue,
               let run = call.args["run"]?.stringValue,
               tap.page == PageFaceKey.turnSteps(session) {
                return try await self.liveStepAct(act, identity: .init(sessionId: session, turnId: turn), run: run)
            }
            if call.action == PartFace.Ask.action { return try await self.asked(call, tap: tap) }
            if call.action == Self.stopWork, tap.page == "desk" { return try await self.stopWork(call, tap) }
            if call.action == Self.correctAction, tap.page.hasPrefix(Self.memoryReadingPage + "/") {
                return try await self.correctMemory(call, tap: tap)
            }
            if ConversationPanes.acts.contains(call.action), tap.door == "mac", tap.page.hasPrefix(PageFaceKey.panes) {
                return try await self.panes.act(call, tap: tap, engine: self)
            }
            if let outcome = try await self.cognitionPageOutcome(call, page: tap.page) {
                if passed != nil { await pages?.changed(page: tap.page) }
                return outcome
            }
            let result: Result<FaceActOutcome, Error>
            do { result = .success(try await tools.personTap(call, tap)) }
            catch { result = .failure(error) }
            if tap.page == "memories" || tap.page.hasPrefix(Self.memoryReadingPage), ["memories.search", "memories.refresh"].contains(call.action) {
                await pages?.changed(page: "memories")
                await phoneMemoryPages?.changed(page: "memories")
            }
            if passed != nil { await pages?.changed(page: tap.page) }
            return try result.get()
        }
    }

    @MainActor private func liveStepAct(_ act: ChatTurnSteering.OwnerAct, identity: MacChatTurnIdentity, run: String) async throws -> FaceActOutcome {
        let session = identity.sessionId
        let turn = identity.turnId
        let runtime = turns.runtime
        let stale = PartCallError(code: "stale_row", message: "The turn moved on before this reached it; nothing changed.")
        switch act {
        case .withdrawUnstarted:
            guard runtime.activeTurnIDsBySession[session] == turn,
                  let lifecycle = runtime.lifecycle(for: session), lifecycle.identity == identity,
                  !lifecycle.presentation.isTerminal, lifecycle.cancellationRequestedAt == nil else { throw stale }
            guard try await ChatTurnSteering.shared.withdrawUnstarted(in: identity, run: run, dataRoot: dataRoot) else { throw stale }
            return .init(words: "Remaining steps will be withdrawn before they start. Running steps can finish.", effects: .known, accepted: true)
        case .stop:
            if case .result(.string(let words)) = try await faceActs.chat.handle(.stop(session: session, expectedTurn: turn), expectedStopRun: run) {
                return .init(words: words, effects: .known, accepted: true)
            }
            return .init(words: "Stop requested.", effects: .known, accepted: true)
        }
    }

    @MainActor func watch(page: String, part: String, signalled: Bool = true, paths: [URL], notifications: [Notification.Name] = [],
                          read: @escaping PartFaces.PacketRead) async {
        await pages.register(page: page, part: part, signalled: signalled, read: read)
        arm(page, paths: paths, notifications: notifications)
    }

    @MainActor func watch(page: String, paths: [URL], notifications: [Notification.Name] = [], read: @escaping PartFaces.Read) async {
        await watch(page: page, paths: paths, notifications: notifications, sourced: {
            let (face, epoch) = try await read()
            return (face, epoch, [:])
        })
    }

    @MainActor func watch(page: String, paths: [URL], notifications: [Notification.Name] = [], sourced: @escaping PartFaces.SourcedRead) async {
        await pages.register(page: page, sourced: sourced)
        arm(page, paths: paths, notifications: notifications)
    }

    @MainActor func watch(page: String, title: String, line: String? = nil, parts: [PartFaces.PagePart]) async {
        await pages.register(page: page, title: title, line: line, parts: parts)
        for part in parts { arm(page, part: part.id, paths: part.paths, notifications: part.notifications) }
    }

    @MainActor func arm(_ page: String, part: String? = nil, paths: [URL], notifications: [Notification.Name] = []) {
        guard !paths.isEmpty || !notifications.isEmpty else { return }
        let pages = self.pages
        Task { @MainActor in
            await EventDeadlinePhysiology.refreshOnChanges(paths: paths, notifications: notifications,
                directoryFiles: pageDirectoryFiles, label: part.map { page + "/" + $0 } ?? page,
                armed: { await pages.armed(page: page, part: part) }) { await pages.changed(page: page, part: part) }
        }
    }

    nonisolated func pageDirectoryFiles(_ directory: URL) throws -> [URL] {
        let path = directory.standardizedFileURL.path
        if path == dataRoot.appendingPathComponent("providers", isDirectory: true).standardizedFileURL.path {
            return try ProviderRouter.observationPaths(dataRoot: dataRoot)
        }
        if path == dataRoot.appendingPathComponent("bots/definitions", isDirectory: true).standardizedFileURL.path {
            return try BotDefinitionStore(dataRoot: dataRoot).definitionFiles()
        }
        if path == dataRoot.appendingPathComponent("agents/recipes", isDirectory: true).standardizedFileURL.path {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    nonisolated func pageFileReading(_ file: URL) throws -> JSONValue? {
        guard file.standardizedFileURL == AbilityStore(dataRoot: dataRoot).runsURL.standardizedFileURL else { return nil }
        return try TrialLevers.reading(dataRoot: dataRoot)
    }
}
