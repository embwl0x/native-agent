import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
// Blueprint: | `ConnectorReadiness+Face.swift` | Connectors' accounts (in name order, each saying what it is or the one thing it needs), kept secrets and shared folders, each its own part of the page; route account effects |

@MainActor
extension ConnectorReadiness {
    nonisolated static let connectionsSection = "accounts"
    nonisolated static let connectionsTitle = "Where I reach"

    func refreshFace(_ parts: String...) async {
        for part in parts { await facePages?.changed(page: "connectors", part: part) }
    }

    func accountsFace() throws -> [PartFace.Section] {
        if case .failure(let error as PartCallError) = accounts, error.code == "not_read" { throw PartFaces.StillReading() }
        let records = try accounts.get().filter { $0.id != "telegram" }
        return [.init(id: Self.connectionsSection, title: Self.connectionsTitle, style: .list, rows: records.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }.map { accountFaceRow($0) })]
    }

    func secretsFace() throws -> [PartFace.Section] {
        guard let entries = try secrets?.get() else { throw PartFaces.StillReading() }
        let rows = entries.map { entry in
            PartFace.Row(id: "secret:" + entry.name, title: entry.name,
                detail: "May go to " + (entry.hosts + entry.programs.map(\.path)).joined(separator: ", ") + (entry.account.map { " · Account " + $0 } ?? ""),
                value: "Granted", at: NativeTimestampFormat.plainZulu(entry.at), symbol: "key",
                actions: [.init(id: "forget", label: "Forget", role: .destructive, call: .init("connector.forget_secret", ["name": .string(entry.name)]))])
        }
        return [.init(id: "secrets", title: "Kept secrets", style: .list,
                      rows: rows.isEmpty ? [.init(id: "secrets-empty", title: "No secrets kept yet.", tone: .quiet)] : rows)]
    }

    func foldersFace() throws -> [PartFace.Section] {
        if let error = workspacesReadError { throw PartCallError(code: "folders_unavailable", message: error) }
        guard let folders = workspaceSnapshot else { throw PartFaces.StillReading() }
        let rows = folders.map { folder in
            let permissions = Set(folder.permissions)
            return PartFace.Row(id: folder.id, title: folder.name, detail: folder.path,
                value: permissions == ["read"] ? "read" : permissions == ["read", "write"] ? "read/write"
                    : folder.permissions.isEmpty ? "Access not recorded" : folder.permissions.joined(separator: "/"),
                symbol: "folder", tone: folder.permissions.isEmpty ? .attention : nil)
        }
        return [.init(id: "folders", title: "Folders I may open", style: .list, rows: rows + [.init(id: "share-folder", title: "Share a folder",
            detail: (rows.isEmpty ? "No folder is shared yet. " : "") + "Choose a folder and its access on your Mac.", symbol: "folder.badge.plus",
            actions: [.init(id: "share-folder", label: "Share a folder", doors: ["mac"], call: .init("connector.share_folder"))])])]
    }

    private func accountFaceRow(_ connector: ConnectorRecord) -> PartFace.Row {
        let connection = ConnectorFaceState(connector)
        let needs = connection.readFailed || connector.enabled && connection.readiness == .needsAuth
        let runs = connector.runtimeStatus?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail: [String?] = if needs { [connector.runtimeDetail ?? connection.statusText.map { $0 + "." }] } else {
            [runs?.isEmpty == false && connector.enabled
                ? [ConnectorFaceState.plainStatus(runs ?? "").map { $0 + "." }, connector.runtimeDetail].compactMap { $0 }.joined(separator: " ")
                : connection.readiness == .needsAuth ? connection.statusText.map { $0 + "." } : nil,
             connector.connectionDescription, connector.connectionAccessLabel.map { $0 + "." }]
        }
        let id: [String: PartFace.Value] = ["id": .string(connector.id)]
        var actions: [PartFace.Action] = []
        if connector.id == "browser" {
            actions.append(.init(id: "browser.show", label: "Show browser", role: .primary, doors: ["mac"], call: .init("browser.show")))
        } else if ConnectorWizardSetupRoute.resolve(provider: connector.id) != .unavailable {
            let connect = connection.readiness == .needsAuth || connection.readiness == .comingSoon
            actions.append(.init(id: "connect", label: connect ? "Connect" : "Reconnect", role: .primary, call: .init("connector.connect", id)))
        }
        if MobileConnectorSnapshot(connector).canDisconnect == true {
            actions.append(.init(id: "connector.disconnect", label: "Disconnect", role: .destructive, call: .init("connector.disconnect", id)))
        }
        return .init(id: connector.id, title: connector.name, detail: detail.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "),
            value: connector.canToggle ? nil : connector.enabled ? connection.statusText : "Off", symbol: "link",
            tone: connection.readFailed ? .failed : needs ? .attention : connector.enabled && connection.readiness == .live ? .live : .quiet,
            actions: actions.isEmpty ? nil : actions,
            control: connector.canToggle ? .toggle(connector.enabled, call: .init(connector.enabled ? "connector.off" : "connector.on", id)) : nil)
    }

    func shareFolder(renderer: UUID?) throws -> HostVerbEffect {
        guard let choose = platform.chooseSharedFolder else {
            throw PartCallError(code: "mac_required", message: "Share a folder on your Mac")
        }
        return { [self] in
            try await connectorVerb {
                guard let selection = try await choose(renderer) else { return "No folder was shared." }
                let result = try await addWorkspace(name: selection.name, path: selection.path, writable: selection.writable)
                guard result.verified else {
                    throw PartCallError(code: "unconfirmed", message: "The saved folder could not be confirmed. Refresh Connectors before sharing it again.")
                }
                return "Shared \(result.added.name) with \(selection.writable ? "read and write" : "read-only") access."
            }
        }
    }

    func forgetSecret(name: String) async throws -> HostVerbEffect {
        try await connectorVerb {
            guard let secrets, try secrets.get().contains(where: { $0.name == name }) else {
                throw PartCallError(code: "stale_secret", message: "That secret is not in the current reading. Refresh Connectors before forgetting it.")
            }
            return { [self] in
                try await connectorVerb {
                    try Keyring.forgetImmediately(name)
                    await refresh()
                    return "The secret was forgotten. What uses it needs a new grant before it can reach there again."
                }
            }
        }
    }

    func connect(id: String, setup: @escaping @MainActor () async throws -> Turn) async throws -> HostVerbEffect {
        let connector = try await connectorVerb {
            guard let record = try accounts.get().first(where: { $0.id == id }) else {
                throw PartCallError(code: "stale_connector", message: "That account is not in the current reading. Refresh Connectors before changing it.")
            }
            guard ConnectorWizardSetupRoute.resolve(provider: id) != .unavailable else {
                throw PartCallError(code: "no_action", message: "That action is not available on this row. Refresh Connectors to read its controls.")
            }
            return record
        }
        return { [self] in
            let turn = try await setup()
            return try await connectorVerb {
                try await raiseSetupCard(id, name: connector.name, why: "You asked to connect \(connector.name).",
                    origin: "face:connectors:connect", turn: turn)
            }
        }
    }

    private func connectorVerb<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as PartCallError { throw error }
        catch { throw PartCallError(code: "connector_action_failed", message: error.localizedDescription + " Refresh Connectors before trying again.") }
    }

    func raiseSetupCard(_ id: String, name: String, why: String, origin: String, turn: Turn) async throws -> String {
        let selected: String?
        if turn[FacePresentationPart.self] != nil { selected = turn.session }
        else { selected = try await Self.currentSession(root: root) }
        guard let session = selected, !session.isEmpty else {
            throw PartCallError(code: "conversation_required",
                message: "Open a chat with me, then choose this again so I can put the \(name) setup card there.")
        }
        let card = InlineInteractionRegistry.connector(id, why: why, dataRoot: root)
        let envelope = TurnEnvelope.native(origin)
        let turn = turn.with(\.session, session).with(\.envelope, envelope).with(\.verifiedSessionID, session)
        guard await interactions.raise(card, sessionID: session, resumable: false,
            origin: envelope, turn: turn) != nil else {
            throw PartCallError(code: "card_unavailable", message: "The \(name) setup card could not be saved. Open chat and choose this again.")
        }
        return "\(name) is waiting on its setup card in chat."
    }

    @concurrent private static func currentSession(root: URL) async throws -> String? {
        try ConversationAnchor.checkedCurrent(dataRoot: root)?.sessionId
    }
}
