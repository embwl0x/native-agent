import SenseCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import ProviderRouting
import DeskCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+Pages.swift` | The pages registered on `engine.pages`: the agent's pages (the part that draws each and its owner's packet read, levers included), the stem's lever pages (their native read), the agent's own pages, and the one way a tap runs a row's call (an ask's to `asked`, the panes told which conversations are answering) |

extension NativeAgentEngine {
    @MainActor func registerPages() async {
        let run: PartFaces.Run = { [tools, weak self, weak pages, weak phoneMemoryPages] call, tap in
            guard let self else { throw CancellationError() }
            if let act = ChatTurnSteering.OwnerAct(rawValue: call.action), tap.door == "mac", tap.decided,
               let session = call.args["session"]?.stringValue, let turn = call.args["turn"]?.stringValue,
               let run = call.args["run"]?.stringValue,
               tap.page == PageFaceKey.turnSteps(session) {
                return try await self.liveStepAct(act, identity: .init(sessionId: session, turnId: turn), run: run)
            }
            if call.action == PartFace.Ask.action { return try await self.asked(call, tap: tap) }
            if ConversationPanes.acts.contains(call.action), tap.door == "mac", tap.page.hasPrefix(PageFaceKey.panes) {
                return try await self.panes.act(call, tap: tap, engine: self)
            }
            if let outcome = try await self.cognitionPageOutcome(call, page: tap.page) {
                await pages?.refresh(page: tap.page)
                return outcome
            }
            let result: Result<FaceActOutcome, Error>
            do { result = .success(try await tools.personTap(call, tap)) }
            catch { result = .failure(error) }
            if tap.page == "memories", ["memories.search", "memories.refresh"].contains(call.action) {
                await pages?.refresh(page: "memories")
                await phoneMemoryPages?.refresh(page: "memories")
            }
            return try result.get()
        }
        await pages.runs(run)
        await phoneMemoryPages.runs(run)
        Task { [panes, runtime = turns.runtime] in
            await EngineFaceProjection.watch(read: { runtime.busySessions }) { busy in await panes.answering(busy) }
        }
        await pages.sees { [live] page in await live.sight(page) }
        await pages.feeds { [live] page, facts in try await live.feed(page: page, facts: facts) }
        let read: PartFaces.DemandRead = { [tools] in try await tools.pageRead($0, envelope: .native("background:page-read")) }
        let document: PartFaces.Call = { [tools] in await tools.face(id: $0, input: $1, version: $2, documentRead: true) }
        await pages.reads(read, project: document)
        await phoneMemoryPages.reads(read, project: document)
        await pages.register(page: "diagnostics", contains: { [dataRoot] item in
            try await RuntimeReadouts.readRunLedger(dataRoot: dataRoot).contains { $0.id == item }
        }, body: { [weak self] item in
            guard let self else { throw CancellationError() }
            return try await self.readDocument(subject: .run(item))
        })
        await pages.register(page: "today")
        Task { [weak self] in
            guard let self else { return }
            await today.start(engine: self)
        }
        await watch(page: "inbox", paths: [], notifications: [], read: inboxFaceRead())
        await watch(page: "trust", paths: trustFacePaths, notifications: trustFaceNotifications, read: trustFace)
        await pages.register(page: "trust", contains: { $0 == Self.trustAsksItem }, item: { [self] _, _ in try await trustAsksFace() })
        Task { @MainActor [macIntegration] in await macIntegration.refreshWatches() }
        desk.faceDidChange = { [weak pages, today] in
            Task {
                await today.waitingChanged()
                await pages?.refresh(page: "desk")
            }
        }
        await watch(page: "desk", part: Self.deskPart, paths: desk.pageUpdatePaths,
              read: { try await self.deskPacket() })
        await pages.register(page: "desk", contains: { [self] item in try await deskItemHandle(item) != nil },
                             readingItem: { [self] item, _ in try await deskItemFace(item) })
        Task { [make, pages] in
            await EngineFaceProjection.watch(read: { (make.allMetadata, make.loaded, make.fault) }) { _ in _ = await pages.refresh(page: "desk") }
        }
        await watch(page: "settings", paths: [
            "trust/policy.json", "config/embeddings.json", "security/mac_integration_permissions.json",
            "research/config.json",
        ].map { dataRoot.appendingPathComponent($0) },
              notifications: [MacIntegrationPermissionStore.DidChange.name, SettingsFaceChange.PlatformDidChange.name, SettingsFaceChange.CognitionDidChange.name,
                              AbilityStore.DidChange.name],
              read: { try await self.settingsFace() })
        Task { [memory, pages] in
            await memory.observePage(.settings) { await pages.refresh(page: "settings") }
        }
        Task { @MainActor [memory, pages] in
            let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            defer { changes.continuation.finish() }
            var iterator = changes.stream.makeAsyncIterator()
            var previous: [String?]?
            while !Task.isCancelled {
                let snapshot = await memory.readEmbeddingSnapshot(onChange: { changes.continuation.yield(()) })
                let current = [snapshot?.effectiveBackend, snapshot?.lastLoadError, memory.embeddingsError]
                if previous != current {
                    previous = current
                    await pages.refresh(page: "settings")
                }
                guard await iterator.next() != nil else { return }
            }
        }
        Task { @MainActor [cognitionView] in
            var previous: SettingsInnerLifeStatus.State?
            for await change in await cognitionView.changes() {
                guard !Task.isCancelled else { return }
                guard change.reason == "bootstrap" || change.reason.hasPrefix("mind:") || change.reason.hasPrefix("configuration:")
                    || change.reason.hasPrefix("provider_lifecycle:") || change.reason.hasPrefix("reflection:") else { continue }
                await cognitionView.refreshVitals()
                let current = SettingsInnerLifeStatus.state(runtime: cognitionView.subconsciousRuntime,
                                                           reflectionRoute: cognitionView.reflectionRoute)
                guard previous != current else { continue }
                previous = current
                NotificationCenter.default.post(SettingsFaceChange.CognitionDidChange())
            }
        }
        await pages.register(page: "memories", part: "native-memories", read: {
            try await self.memory.checkPageObservation(.memories)
            return try await self.memoriesPacket()
        })
        await phoneMemoryPages.register(page: "memories", part: "native-memories", read: {
            try await self.memory.checkPageObservation(.memories)
            return try await self.memoriesPacket(surface: "ios")
        })
        let refreshMemories: @Sendable () async -> Void = { [pages, phoneMemoryPages] in
            await pages.refresh(page: "memories")
            await phoneMemoryPages.refresh(page: "memories")
        }
        Task { [memory] in await memory.observePage(.memories, changed: refreshMemories) }
        Task { [dataRoot] in
            let events = await EventDeadlinePhysiology.readEvents(paths: [dataRoot.appendingPathComponent("memory/profile.json")],
                notifications: [AgentPeerStore.TrustDidChange.name, .NSCalendarDayChanged])
            for await _ in events.stream {
                guard !Task.isCancelled else { break }
                await refreshMemories()
            }
            await events.cancel()
        }
        watchPersonalityAvailability()
        await watch(page: "personality", part: "native-personality", paths: personalityPaths, notifications: [ChatGPTAccountModelRefresh.DidRefresh.name],
              read: { try await self.personalityPacket() })
        await watch(page: "providers", paths: [], read: providers.faceRead(on: pages))
        await watch(page: "connectors", paths: connectorsFacePaths, notifications: Self.connectorsFaceNotifications, read: connectorsFaceRead())
        await pages.register(page: "connectors", body: connectorsFaceBody())
        await watch(page: "capabilities", paths: CapabilitiesFace.paths(dataRoot), notifications: CapabilitiesFace.notifications,
              read: CapabilitiesFace.reader(self))
        await pages.register(page: "capabilities", body: CapabilitiesFace.body(self))
        await watch(page: "diagnostics", part: "native-diagnostics", paths: [], notifications: [TranscriptsFacade.SessionIndexDidChange.name],
              read: { [self] in try await diagnosticsPacket() })
        await watch(page: "home", part: "native-home", paths: [], read: homePacketRead())
        await watch(page: "bots", paths: ContactThreadReadouts.helperPaths(dataRoot), notifications: [BotRunQueue.DidChange.name, ShelfStore.DidChange.name,
            ContactThreadReadouts.HelpersDidChange.name, TranscriptsFacade.SessionIndexDidChange.name],
            read: BotsFace.reader(self))
        await pages.register(page: "bots", contains: { BotsFace.isDocument($0) }, body: BotsFace.body(self))
        await watch(page: "dreams", part: "native-dreams", paths: [dataRoot.appendingPathComponent("dream_diary", isDirectory: true),
            TrustCenter.policyURL(dataRoot: dataRoot)], read: { try await self.dreamsPacket() })
        await pages.register(page: "dreams", contains: { _ in true }, item: { [self] item, request in
            let reading = try await dreamsPresentation(item, request: request)
            return try await collectionItemFace(reading, part: "native-dreams")
        })
        await pages.register(page: "dreams", contains: { $0.hasPrefix("entry:") }, body: { [self] item in
            try await collectionDocument(page: "dreams", item: item)
        })
        await watch(page: "knowledge", part: "native-graph", paths: [TrustCenter.policyURL(dataRoot: dataRoot)], read: {
            try await self.memory.checkPageObservation(.graph)
            return try await self.graphPacket()
        })
        Task { [memory, pages] in
            await memory.observePage(.graph) { await pages.refresh(page: "knowledge") }
        }
        await pages.register(page: "knowledge", contains: { _ in true }, item: { [self] item, request in
            let reading = try await graphPresentation(item, request: request)
            return try await collectionItemFace(reading, part: "native-graph")
        })
        await pages.register(page: "knowledge", contains: { $0.hasPrefix("summary:") }, body: { [self] item in
            try await collectionDocument(page: "knowledge", item: item)
        })
        await registerCognitionPages()
        Task { await pages.ownPages() }
    }

    @MainActor private func liveStepAct(_ act: ChatTurnSteering.OwnerAct, identity: MacChatTurnIdentity, run: String) async throws -> FaceActOutcome {
        let session = identity.sessionId
        let turn = identity.turnId
        let runtime = turns.runtime
        let stale = PartCallError(code: "stale_row", message: "This page changed after it was shown. Read the page again before acting.")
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

    @MainActor func watch(page: String, part: String, paths: [URL], notifications: [Notification.Name] = [],
                          read: @escaping PartFaces.PacketRead) async {
        await pages.register(page: page, part: part, read: read)
        let pages = self.pages
        Task { @MainActor in
            await EventDeadlinePhysiology.refreshOnChanges(paths: paths, notifications: notifications,
                directoryFiles: pageDirectoryFiles, label: page) { await pages.refresh(page: page) }
        }
    }

    @MainActor func watch(page: String, paths: [URL], notifications: [Notification.Name] = [], read: @escaping PartFaces.Read) async {
        await pages.register(page: page, read: read)
        let pages = self.pages
        Task { @MainActor in
            await EventDeadlinePhysiology.refreshOnChanges(paths: paths, notifications: notifications,
                directoryFiles: pageDirectoryFiles, label: page) { await pages.refresh(page: page) }
        }
    }

    nonisolated func pageDirectoryFiles(_ directory: URL) throws -> [URL] {
        let path = directory.standardizedFileURL.path
        if path == dataRoot.appendingPathComponent("dream_diary", isDirectory: true).standardizedFileURL.path {
            return try FileBackedDreamDiary(dataRoot: dataRoot).observationPaths()
        }
        if path == dataRoot.appendingPathComponent("providers", isDirectory: true).standardizedFileURL.path {
            return try ProviderRouter.observationPaths(dataRoot: dataRoot)
        }
        if path == defaultPersonaRoot(dataRoot: dataRoot).appendingPathComponent("skills/bodies").standardizedFileURL.path {
            return try InstalledSkillInventory.files(dataRoot: dataRoot)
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
        guard file.standardizedFileURL == dataRoot.appendingPathComponent("abilities/state.json").standardizedFileURL else { return nil }
        return try TrialLevers.reading(dataRoot: dataRoot)
    }
}
