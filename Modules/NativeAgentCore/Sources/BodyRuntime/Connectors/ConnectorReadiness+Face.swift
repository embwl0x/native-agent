import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
// Blueprint: | `ConnectorReadiness+Face.swift` | Read accounts, secrets and workspace rows and route account effects |

@MainActor
extension ConnectorReadiness {
    func faceReader(pages: PartFaces) -> PartFaces.Read {
        facePages = pages
        return { try await self.readFace() }
    }

    func refreshFace() async {
        await facePages?.refresh(page: "connectors")
    }

    @concurrent nonisolated func readFace() async throws -> (face: PartFace, epoch: UInt64) {
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        let state = await MainActor.run {
            (accounts: accounts, secrets: secrets, workspacesReadError: workspacesReadError, workspaceSnapshot: workspaceSnapshot)
        }
        let accountRows: [PartFace.Row]
        let line: String
        switch state.accounts {
        case .failure(let error):
            accountRows = [notice("accounts-unavailable", error.localizedDescription)]
            line = "Connected accounts are unread; refresh Connectors to read them."
        case .success(let records):
            let accounts = records.map { (record: $0, connection: ConnectorFaceState($0)) }
            let on = records.filter(\.enabled).count
            let waiting = accounts.filter { $0.record.enabled && $0.connection.needsAttention }.map { $0.record.name }
            line = "\(on) of \(records.count) \(records.count == 1 ? "connection is" : "connections are") on. "
                + (waiting.isEmpty ? "No account is asking for setup."
                    : ListFormatter.localizedString(byJoining: waiting) + (waiting.count == 1 ? " needs" : " need") + " your attention.")
            accountRows = accounts.isEmpty ? [.init(id: "accounts-empty", title: "No accounts are listed.", tone: .quiet)]
                : accounts.sorted {
                    if $0.connection.readiness != $1.connection.readiness {
                        return $0.connection.readiness.rawValue < $1.connection.readiness.rawValue
                    }
                    if $0.record.enabled != $1.record.enabled { return $0.record.enabled }
                    return $0.record.name.localizedCaseInsensitiveCompare($1.record.name) == .orderedAscending
                }.map { accountFaceRow($0.record, connection: $0.connection) }
        }
        var emptyRows: [PartFace.Row] = []
        let secretRows: [PartFace.Row]
        switch state.secrets {
        case nil:
            secretRows = [notice("secrets-unread", "Kept secrets have not been read yet. Refresh Connectors to read them.")]
        case .failure(let error)?:
            secretRows = [notice("secrets-unavailable", "Kept secrets could not be read: \(error.localizedDescription)")]
        case .success(let entries)?:
            secretRows = entries.map { entry in
                let destinations = (entry.hosts + entry.programs.map(\.path)).joined(separator: ", ")
                return .init(id: "secret:" + entry.name, title: entry.name,
                    detail: "May go to " + destinations + (entry.account.map { " · Account " + $0 } ?? ""),
                    value: "Granted", at: NativeTimestampFormat.plainZulu(entry.at), symbol: "key",
                    actions: [.init(id: "forget", label: "Forget", role: .destructive,
                                    call: .init("connector.forget_secret", ["name": .string(entry.name)]))])
            }
            if entries.isEmpty { emptyRows.append(.init(id: "secrets-empty", title: "No secrets kept yet.", tone: .quiet)) }
        }
        let share = PartFace.Action(id: "share-folder", label: "Share a folder", doors: ["mac"], call: .init("connector.share_folder"))
        var folderRows: [PartFace.Row]
        if let error = state.workspacesReadError {
            folderRows = [notice("folders-unavailable", "Shared folders could not be read: " + error)]
        } else if let folders = state.workspaceSnapshot {
            folderRows = folders.map { folder in
                let access: String
                let permissions = Set(folder.permissions)
                if permissions == Set(["read"]) { access = "read" }
                else if permissions == Set(["read", "write"]) { access = "read/write" }
                else { access = folder.permissions.isEmpty ? "Access not recorded" : folder.permissions.joined(separator: "/") }
                return .init(id: folder.id, title: folder.name, detail: folder.path, value: access, symbol: "folder",
                    tone: folder.permissions.isEmpty ? .attention : nil)
            }
            if folders.isEmpty {
                emptyRows.append(.init(id: "folders-empty", title: "No folder is shared yet.", symbol: "folder", tone: .quiet))
                emptyRows.append(.init(id: "share-folder", title: "Share a folder", detail: "Choose a folder and its access on your Mac.",
                    symbol: "folder.badge.plus", actions: [share]))
            }
        } else {
            folderRows = [notice("folders-unread", "Shared folders have not been read yet. Refresh Connectors to read them.")]
        }
        if !folderRows.isEmpty {
            folderRows.append(.init(id: "share-folder", title: "Share a folder", detail: "Choose a folder and its access on your Mac.",
                symbol: "folder.badge.plus", actions: [share]))
        }
        let sections: [PartFace.Section] = [
            .init(id: Self.connectionsSection, title: "Where I reach", style: .list, rows: accountRows),
            .init(id: "secrets", title: "Kept secrets", style: .list, rows: secretRows),
            .init(id: "folders", title: "Folders I may open", style: .list, rows: folderRows),
            .init(id: "nothing-yet", title: "Secrets and folders", style: .list, rows: emptyRows),
        ]
        return (.init(title: "Connectors", line: line, sections: sections.filter { !$0.rows.isEmpty }), epoch)
    }

    nonisolated static let connectionsSection = "accounts"

    nonisolated private func notice(_ id: String, _ words: String) -> PartFace.Row {
        .init(id: id, title: words, tone: .attention)
    }

    nonisolated private func accountFaceRow(_ connector: ConnectorRecord, connection: ConnectorFaceState) -> PartFace.Row {
        var detail = connector.connectionDescription
        if connector.canToggle || !connector.enabled { detail = connection.statusSentence + "\n" + detail }
        else if let said = connection.statusDetail { detail = said + "\n" + detail }
        if let status = connector.runtimeStatus, !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            detail += "\nLive connection: " + ConnectorFaceState.plainStatus(status)
                + (connector.runtimeDetail.map { " · " + $0 } ?? "")
        }
        if let access = connector.connectionAccessLabel { detail += "\n" + access }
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
        let toggle = PartFace.Control.toggle(connector.enabled, call: .init(connector.enabled ? "connector.off" : "connector.on", id))
        let tone: PartFace.Tone = connection.readFailed ? .failed : connector.enabled && connection.readiness == .live ? .live
            : connection.needsAttention ? .attention : .quiet
        return .init(id: connector.id, title: connector.name, detail: detail,
            value: connector.canToggle ? nil : connector.enabled ? connection.statusText : "Off", symbol: "link", tone: tone,
            actions: actions.isEmpty ? nil : actions, control: connector.canToggle ? toggle : nil)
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
