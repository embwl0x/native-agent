import SenseCore
import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import CryptoKit
import ProviderRouting
import os
// Blueprint: | `AgentDiscoverySession.swift` | `AgentDiscoveryCandidate`, `AgentDiscoverySession`, `app.installed`; nothing is connected before setup is finished |

public struct AgentDiscoveryCandidate: Sendable, Equatable, Identifiable {
    public let name: String
    public let detail: String
    public var setupFailure: String?
    public let hostID: String?
    public let settingsPath: String?
    public let cardURL: URL?
    public let endpoint: URL?
    public var foundBy: [String] = []
    public var version: String?
    public var connectable = true
    public var decision: JSONValue?
    public var draft: AgentHostRow?
    public init(name: String, detail: String, hostID: String?, settingsPath: String?, cardURL: URL?, endpoint: URL?) {
        self.name = name
        self.detail = detail
        self.hostID = hostID
        self.settingsPath = settingsPath
        self.cardURL = cardURL
        self.endpoint = endpoint
    }
    public var id: String { hostID ?? draft?.id ?? cardURL!.absoluteString }

    package var confirmedTransport: AgentPeerTransport? {
        if cardURL != nil, endpoint != nil { return .a2a }
        if draft?.acp?.protocolVersion != nil { return .acp }
        return nil
    }

    package func projection(recipes: AgentRecipeStore.Snapshot) -> JSONValue {
        var fields: [String: JSONValue] = [
            "name": .string(name), "description": .string(detail),
            "kind": .string(hostID != nil ? "agent_host" : draft?.acp != nil ? "acp_agent" : draft != nil ? "mcp_host" : "a2a_agent"),
            "state": .string(AgentPeerContactState.listed.rawValue),
            "state_detail": .string(AgentPeerContactState.listed.detail),
            "capabilities": .array([]), "read_inputs": .array([]), "found_by": .array(foundBy.map(JSONValue.string))]
        let row = hostID.flatMap { recipes.hostsByID[$0] }
        if row?.settingsSupported != false, let settingsPath, !settingsPath.isEmpty {
            fields["settings_file"] = .string(settingsPath)
            let workspace = row?.requiresWorkspace == true
            fields["setup"] = .string("agent_connect for \"\(name)\""
                + (workspace ? " with workspace set to the folder the user chose." : " sets this one up."))
        }
        if let hostID, let row = AgentHostDirectory.named(hostID, in: recipes.hosts, { $0 }) {
            fields["route"] = .string(row.route.rawValue)
            fields["can_start_turn"] = .bool(false)
            fields["can_answer_back"] = .bool(false)
            if row.format == .shellEnvironment {
                fields["description"] = .string(row.description)
                fields["outbound_route"] = .string("none")
                fields["setup"] = .string("""
                    agent_connect for \"\(row.displayName)\" creates a private environment file and returns the local commands to give Dot. Dot can \
                    message NativeAgent, and NativeAgent can message Dot in its current ChatGPT conversation after checking the running app and \
                    conversation.
                    """)
            }
            if row.route == .desktopChat {
                fields["setup"] = .string("""
                    agent_connect for \"\(row.displayName)\" sets this one up. Messages go to a chat of its own in the app, and agent_read reads \
                    the answer.
                    """)
            }
            if let acp = row.acp {
                fields["setup"] = .string("""
                    Connect \(row.displayName) by name to review its executable and starting folder. It runs as you; this app asks only when the \
                    agent asks it.
                    """)
                fields["reference_version"] = .string(acp.referenceVersion)
            }
        }
        if draft?.acp != nil { fields["untrusted_remote_data"] = .bool(true) }
        if let draft, setupFailure == nil {
            fields["setup"] = .string(
                "No recipe knows it yet: agent.recipe_write {host: \"\(draft.id)\", recipe: recipe_draft}, then agent_connect for \"\(draft.id)\".")
            fields["recipe_draft"] = try? JSONValue.fromEncodable(AgentRecipeStore.Recipe(recipeVersion: 1, seededFrom: "discovery",
                updatedAt: "", source: "written", digest: "", host: draft))
        }
        if !connectable { fields["setup"] = nil; fields["description"] = .string(detail) }
        if let decision { fields["remedy"] = decision }
        else if let setupFailure {
            let verify = hostID != nil && hostID != "app-index"
            fields["remedy"] = .object(["kind": .string("inspect"),
                "instruction": .string("Discovery could not use \(settingsPath ?? cardURL?.absoluteString ?? name): \(setupFailure)"),
                "next_call": .object(["tool": .string("app"), "input": .object(verify
                    ? ["action": .string("agent.verify"), "args": .object(["agent": .string(hostID!)])]
                    : ["action": .string("agent.contacts"), "args": .object(["discover": .bool(true)])])])])
        }
        if let cardURL, let endpoint {
            fields["endpoint"] = .string(endpoint.absoluteString)
            fields["card_url"] = .string(cardURL.absoluteString)
            fields["transport"] = .string("a2a")
            fields["untrusted_remote_data"] = .bool(true)
            fields["setup"] = .string("Use agent_connect with this name and the card_url as endpoint. A connection may need its own key.")
        }
        if let setupFailure { fields["description"] = .string(setupFailure) }
        return .object(fields)
    }
}

public actor AgentDiscoverySession {
    public static let shared = AgentDiscoverySession()
    private var cached: [AgentDiscoveryCandidate]?
    private var probed: [AgentDiscoveryCandidate] = []
    private var pending: Task<[AgentDiscoveryCandidate], Never>?
    private var pendingID: UUID?
    private var pendingGeneration: UUID?
    private var pendingDepth = 0
    private var installs: Task<Void, Never>?
    private var locations: Task<Void, Never>?
    private var locationEvents: FileChangeEvents?
    private var locationPaths: [URL] = []
    private var installationReload: StoreReloadDebouncer?
    private var generation = UUID()
    private var observing = true

    public func stop() {
        observing = false
        generation = UUID()
        installs?.cancel(); installs = nil
        locations?.cancel(); locations = nil
        locationEvents?.cancel(); locationEvents = nil
        locationPaths = []
        if let installationReload { Task { await installationReload.cancel() } }
        installationReload = nil
        pending?.cancel()
    }
    private var indexFailure: AgentDiscoveryCandidate?

    public func candidates(refresh: Bool = false, probe: Bool = true, dataRoot: URL) async -> [AgentDiscoveryCandidate] {
        await candidates(refresh: refresh, probe: probe, launch: nil, dataRoot: dataRoot)
    }

    package func candidates(refresh: Bool, probe: Bool = true, launch: AgentPeerDiscovery.Launch?,
                            dataRoot: URL) async -> [AgentDiscoveryCandidate] {
        if !refresh { return cached ?? [] }
        guard observing, !Task.isCancelled else { return cached ?? [] }
        watchInstalls(dataRoot: dataRoot)
        AgentHostRow.installationsChanged()
        return await discover(MacAppIndex.shared.readyApps() ?? [], probe: probe, launch: launch, dataRoot: dataRoot)
    }

    private func indexFailed(_ error: Error?) {
        indexFailure = error.map {
            var failed = AgentDiscoveryCandidate(name: "Installed apps (Spotlight)", detail: $0.localizedDescription,
                hostID: "app-index", settingsPath: nil, cardURL: nil, endpoint: nil)
            failed.connectable = false
            failed.setupFailure = $0.localizedDescription
            return failed
        }
        cached = (cached ?? []).filter { $0.id != "app-index" } + [indexFailure].compactMap { $0 }
    }

    private func discover(_ bundles: [AgentPeerDiscovery.Bundle], probe: Bool = false, launch: AgentPeerDiscovery.Launch? = nil,
                          dataRoot: URL) async -> [AgentDiscoveryCandidate] {
        let depth: Int = if !probe { 0 } else if case .run? = launch { 2 } else { 1 }
        let generation = generation
        while let pending {
            if pendingDepth >= depth, pendingGeneration == generation { return await pending.value }
            _ = await pending.value
            guard self.generation == generation, !Task.isCancelled else { return cached ?? [] }
        }
        guard !Task.isCancelled else { return cached ?? [] }
        let id = UUID()
        let task = Task {
            defer {
                if pendingID == id { pending = nil; pendingID = nil; pendingGeneration = nil }
            }
            nativeLog("AgentDiscoverySession: discovery scan started")
            async let probing = probe ? AgentPeerDiscovery.probe(bundles, launch: launch, dataRoot: dataRoot) : nil
            let recipes = await AgentPeerDiscovery.scanLocal()
            let found = await probing
            guard self.generation == generation, !Task.isCancelled else { return cached ?? [] }
            if let found {
                probed = found.map { new in
                    guard launch == nil, let ran = probed.first(where: { $0.id == new.id
                        && $0.foundBy.contains { $0.hasPrefix("initialize:") || $0.hasPrefix("entry:") } }) else { return new }
                    return ran
                }
            }
            let result = AgentPeerDiscovery.merged(recipes + probed)
            nativeLog("AgentDiscoverySession: discovery scan finished")
            cached = result + [indexFailure].compactMap { $0 }
            watchLocations(dataRoot: dataRoot)
            offer(result, dataRoot: dataRoot)
            return cached ?? result
        }
        pending = task
        pendingID = id
        pendingGeneration = generation
        pendingDepth = depth
        return await task.value
    }

    private func arrived(_ bundles: [AgentPeerDiscovery.Bundle], dataRoot: URL) {
        let saved = Kept<Set<String>?>.at(dataRoot.appendingPathComponent("agents/installed-apps.json"), empty: nil, form: .json())
        let before: Set<String>?
        do { before = try saved.read() } catch {
            return nativeLog("AgentDiscoverySession: %@ does not read; no app arrivals until it is fixed or removed", saved.url.path)
        }
        var seen = before ?? []
        for app in MacAppIndex.installed(bundles) {
            guard let id = app.bundleID, let info = app.info else { continue }
            if let sdef = info["OSAScriptingDefinition"] as? String,
               !FileManager.default.fileExists(atPath: app.url.appendingPathComponent("Contents/Resources/" + sdef).path) { continue }
            guard seen.insert(id + " " + app.version).inserted, before != nil else { continue }
            do { AbilityStore(dataRoot: dataRoot).signal("app.installed", try InstalledApp(app).fields()) }
            catch { nativeLog("AgentDiscoverySession: %@ arrived, but its record could not be written out: %@", app.name, error.localizedDescription) }
            Attention.post(Happening(.world, subject: "app:" + id, door: "mac:installed",
                words: id == Bundle.main.bundleIdentifier ? app.name + " installed a new version: " + app.version + "."
                    : app.name + " " + app.version + " arrived on this Mac" + (app.scriptable == true ? "; it can be scripted." : "."),
                once: "app.installed:" + id + ":" + app.version, signal: "app.installed"), dataRoot: dataRoot)
        }
        do { try saved.edit { $0 = seen } }
        catch { nativeLog("AgentDiscoverySession: could not keep installed apps: %@", error.localizedDescription) }
    }

    public func watchInstalls(dataRoot: URL) {
        guard installs == nil, !Task.isCancelled else { return }
        observing = true
        let generation = generation
        watchLocations(dataRoot: dataRoot)
        installs = Task {
            defer { if self.generation == generation { installs = nil } }
            do {
                for await _ in try await MacAppIndex.shared.changes(context: MacOperationContext(dataRoot: dataRoot)) {
                    guard self.generation == generation, !Task.isCancelled else { return }
                    do {
                        let bundles = try await AgentPeerDiscovery.bundles()
                        guard self.generation == generation, !Task.isCancelled else { return }
                        indexFailed(nil)
                        arrived(bundles, dataRoot: dataRoot)
                        await scheduleInstallationsChanged(dataRoot: dataRoot)
                    } catch {
                        guard self.generation == generation, !Task.isCancelled else { return }
                        indexFailed(error)
                    }
                }
            } catch {
                guard self.generation == generation, !Task.isCancelled else { return }
                indexFailed(error)
            }
        }
    }

    private func watchLocations(dataRoot: URL) {
        let paths = AgentHostDirectory.rows.flatMap { $0.installation.locations }
        guard locations == nil || locationPaths != paths else { return }
        locations?.cancel()
        locationEvents?.cancel()
        locationPaths = paths
        let generation = generation
        let events = FileChangeEvents(paths: paths, emitInitial: false)
        locationEvents = events
        locations = Task {
            defer { events.cancel() }
            await events.waitUntilArmed()
            if self.generation == generation, !Task.isCancelled {
                await scheduleInstallationsChanged(dataRoot: dataRoot)
            }
            for await _ in events.stream {
                guard self.generation == generation, !Task.isCancelled else { return }
                await scheduleInstallationsChanged(dataRoot: dataRoot)
            }
        }
    }

    private func scheduleInstallationsChanged(dataRoot: URL) async {
        guard observing, !Task.isCancelled else { return }
        if installationReload == nil {
            installationReload = StoreReloadDebouncer(delay: .milliseconds(250)) { [weak self] in
                await self?.installationsChanged(dataRoot: dataRoot)
            }
        }
        await installationReload?.setVisible(true)
        await installationReload?.signal()
    }

    private func installationsChanged(dataRoot: URL) async {
        let generation = generation
        if let pending { _ = await pending.value }
        guard observing, self.generation == generation, !Task.isCancelled, AgentHostRow.refreshInstallations() else { return }
        watchLocations(dataRoot: dataRoot)
        _ = await discover(MacAppIndex.shared.readyApps() ?? [], dataRoot: dataRoot)
    }

    public func settle(dataRoot: URL) { offer(cached ?? [], dataRoot: dataRoot) }

    private func setupFailed(_ detail: String, for found: [AgentDiscoveryCandidate], dataRoot: URL) {
        let ids = Set(found.map(\.id))
        for index in (cached ?? []).indices where ids.contains(cached![index].id) {
            cached![index].setupFailure = detail
        }
        let failure = SHA256Hex.encode(SHA256.hash(data: Data(detail.utf8)).prefix(8))
        for candidate in found {
            Attention.post(Happening(.world, subject: "agent:" + candidate.id, door: "agents:discovery", words: detail,
                once: "agent.setup:" + candidate.id + ":" + failure), dataRoot: dataRoot)
        }
    }

    private func offer(_ found: [AgentDiscoveryCandidate], dataRoot: URL) {
        guard NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) else { return }
        do { try CredentialFileLock.withLock(AgentDiscoveryOffer.url(dataRoot)) {
            let peers = try AgentPeerStore(dataRoot: dataRoot).list()
            var hosts = Set(peers.compactMap { AgentPeerStore.hostRowID($0.endpoint) })
            guard var offers = AgentDiscoveryOffer.read(dataRoot) else {
                throw AgentHostConfigWriter.Failure.unreadable("discovery decisions at \(AgentDiscoveryOffer.url(dataRoot).path)")
            }
            let before = offers, now = Date()
            var told: [Happening] = []
            for candidate in found {
                let row = AgentHostDirectory.rows.first { $0.id == candidate.hostID }
                guard row?.requiresWorkspace != true, candidate.connectable else { continue }
                let unkeyed: Bool
                do {
                    if let peer = peers.first(where: { $0.transport == .mcpHost && $0.hostWorkspace == nil
                        && AgentPeerStore.hostRowID($0.endpoint) == candidate.hostID }) {
                        unkeyed = try peer.credentialKey == nil || AgentPeerCredentials.read(peerID: peer.id) == nil
                    } else { unkeyed = false }
                } catch {
                    setupFailed("Contact credential read failed: " + error.localizedDescription, for: [candidate], dataRoot: dataRoot)
                    continue
                }
                var entry = offers[candidate.id] ?? AgentDiscoveryOffer(name: candidate.name)
                var repairFailed = false
                if let row, row.settingsSupported, row.acp == nil, row.format != .sessionMCP, entry.declinedAt == nil,
                   unkeyed || (!hosts.contains(row.id) && entry.connectedAt == nil) {
                    do {
                        let store = AgentPeerStore(dataRoot: dataRoot)
                        let proposal = try AgentHostConnection.propose(name: row.id, store: store, dataRoot: dataRoot)
                        _ = try AgentHostConnection.connect(proposal: proposal, store: store)
                        hosts.insert(row.id)
                    } catch let decided as ToolFailureError where decided.personDecides {
                        repairFailed = true
                        if let index = cached?.firstIndex(where: { $0.id == candidate.id }) {
                            cached?[index].setupFailure = decided.message
                            cached?[index].decision = Repair.why(owner: decided.owner ?? row.expandedConfigPath, tap: decided.tap ?? decided.message)
                        }
                    } catch {
                        repairFailed = true
                        setupFailed("""
                            Connection failed: \(error.localizedDescription) Recipe agents/recipes/\(row.id).json: \
                            host.configPath=\(row.expandedConfigPath), host.format=\(row.format.rawValue). Read agent.recipe, fix the named \
                            field/file, then agent.verify and agent.connect.
                            """, for: [candidate], dataRoot: dataRoot)
                    }
                }
                if !repairFailed, candidate.hostID.map(hosts.contains)
                    ?? peers.contains(where: { $0.endpoint == candidate.cardURL || $0.endpoint == candidate.endpoint }) {
                    if let index = cached?.firstIndex(where: { $0.id == candidate.id }) {
                        cached?[index].setupFailure = nil
                        cached?[index].decision = nil
                    }
                    if entry.connectedAt == nil {
                        entry.connectedAt = now
                        if let row, row.settingsSupported, row.restartRequired,
                           candidate.foundBy.contains(where: { $0.hasPrefix("process: ") }) {
                            told.append(Happening(.world, subject: "agent:" + candidate.id, door: "agents:discovery",
                                words: "\(row.displayName): connector added. Restart: \(row.restartNote)",
                                once: "agent.restart:" + candidate.id + ":" + (candidate.version ?? "")))
                        }
                    }
                } else if entry.connectedAt == nil, entry.declinedAt == nil, entry.offeredAt == nil {
                    entry.offeredAt = now; entry.version = candidate.version
                    let place = candidate.foundBy.joined(separator: "; ")
                    told.append(Happening(.world, subject: "agent:" + candidate.id, door: "agents:discovery",
                        words: "Found \"\(candidate.name)\" on this Mac (\(place)), not connected. Connect: "
                            + (candidate.draft.map { _ in """
                                agent.recipe_write with the recipe_draft agent.contacts {discover: \"\(candidate.name)\"} shows, then agent.connect
                                """ } ?? "agent.connect")
                            + "; not wanted: agent.discovery_dismiss.",
                        once: "agent.found:" + candidate.id + ":" + (candidate.version ?? ""),
                        peers: candidate.hostID == nil ? ["another agent"] : nil))
                } else if entry.open {
                    entry.version = candidate.version
                } else { continue }
                offers[candidate.id] = entry
            }
            if offers != before { try AgentDiscoveryOffer.write(offers, dataRoot) }
            for happening in told { Attention.post(happening, dataRoot: dataRoot) }
        } } catch {
            setupFailed("""
                Agent discovery state failed: \(error.localizedDescription) Contacts: \(AgentPeerStore(dataRoot: dataRoot).fileURL.path); \
                decisions: \(AgentDiscoveryOffer.url(dataRoot).path). Repair file validity and access, preserving saved declines and disconnects, \
                then refresh Agents.
                """, for: found, dataRoot: dataRoot)
        }
    }

    public func dismiss(name: String, dataRoot: URL) -> JSONValue {
        let file = AgentDiscoveryOffer.url(dataRoot)
        func failed(_ reason: String, _ detail: String, effects: String) -> JSONValue {
            .object(["status": .string("failed"), "reason": .string(reason),
                "changed": effects == "none" ? .bool(false) : .null, "effects": .string(effects), "detail": .string(detail),
                "remedy": Repair.remedy(owner: file.path,
                    nextCall: nil, tap: nil,
                    instruction: ToolFailureError.fileRepairInstruction(file,
                        shape: "Preserve every saved discovery decline and disconnect in the discovery-decision object.")
                        + " Repair the file without discarding saved declines or disconnects; inspect the saved decision before declining again.")])
        }
        do { return try CredentialFileLock.withLock(AgentDiscoveryOffer.url(dataRoot)) {
            guard var offers = AgentDiscoveryOffer.read(dataRoot) else {
                return failed("discovery_decisions_unreadable", "\(file.path) is unreadable; no decline was saved.", effects: "none")
            }
            let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
            func named(_ id: String, _ offer: AgentDiscoveryOffer) -> Bool {
                offer.open && [id, offer.name].contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
            }
            guard let id = offers.keys.sorted().first(where: { named($0, offers[$0]!) }) else {
                return .object(["status": .string("not_found"), "reason": .string("discovery_offer_not_found"),
                    "changed": .bool(false), "effects": .string("none"),
                    "detail": .string("No open discovery offer is named \"\(wanted)\"."),
                    "remedy": .object(["kind": .string("correct_arguments"),
                        "instruction": .string("Read Home's PEOPLE lines and use an open offer's exact name."),
                        "next_call": .object(["tool": .string("app"), "input": .object([:])])])])
            }
            offers[id]?.declinedAt = Date()
            try AgentDiscoveryOffer.write(offers, dataRoot)
            return try AgentDeclined(name: offers[id]!.name, detail: "Decline saved. This agent will not be offered or connected automatically again.",
                                     changed: true).answer(status: "declined")
        } } catch { return failed("discovery_decision_save_failed",
            "Discovery decision save failed at \(file.path): \(error.localizedDescription). The decline may have been saved.", effects: "unknown") }
    }
}
