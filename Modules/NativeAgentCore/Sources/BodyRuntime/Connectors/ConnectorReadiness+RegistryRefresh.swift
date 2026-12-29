import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `ConnectorReadiness+RegistryRefresh.swift` | Refresh connector workspaces and actions through `LatestRead` |

@MainActor
extension ConnectorReadiness {
    @discardableResult
    public func refreshWorkspaces() async throws -> [WorkspaceRecord] {
        let result: Result<[WorkspaceRecord], Error> = await workspacesRead.read({
            do { return .success(try ConnectorRegistryActions.listWorkspaces(root: root)) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let rows): workspaceSnapshot = rows; workspacesReadError = nil
            case .failure(let error): workspacesReadError = error.localizedDescription
            }
        })
        await refreshFace("folders")
        return try result.get()
    }

    @discardableResult
    public func refreshActions() async throws -> ConnectorActionRegistry {
        try await refreshActions(includingAccounts: false).actions.get()
    }

    public func refreshActions(includingAccounts: Bool) async -> (accounts: Result<[ConnectorRecord], Error>, actions: Result<ConnectorActionRegistry, Error>) {
        let reading = await actionsRead.read({
            let rows: Result<[ConnectorRecord], Error>
            if includingAccounts { rows = await refresh() }
            else {
                do { rows = .success(try await Self.readConnectorRecords(root: root, platform: platform)) }
                catch { rows = .failure(error) }
            }
            let registry: Result<ConnectorActionRegistry, Error>
            do { registry = .success(try await ConnectorActionRegistry.read(dataRoot: root, connectors: rows.get())) }
            catch { registry = .failure(error) }
            return (rows, registry)
        }, publish: { reading in
            switch reading.1 {
            case .success(let registry): actions = registry; actionsReadError = nil
            case .failure(let error): actionsReadError = error.localizedDescription
            }
        })
        await capabilitiesDidChange?()
        return reading
    }

    public func addWorkspace(name: String, path: String, writable: Bool) async throws -> (added: WorkspaceRecord, refreshed: [WorkspaceRecord],
        verified: Bool) {
        let result = try await ConnectorRegistryActions.addWorkspace(name: name, path: path,
            permissions: writable ? ["read", "write"] : ["read"], root: root)
        workspacesRead.write {
            workspaceSnapshot = result.refreshed
            workspacesReadError = nil
        }
        await refreshFace("folders")
        return result
    }

}
