import Foundation
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `RuntimeJSONStoresCheck.swift` | Read saved JSON stores through checked owners where available |

public struct RuntimeJSONStoresCheck: DoctorCheck {
    public let id: String = "runtime_json_stores"
    public let title: String = "Runtime JSON Stores"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let checkedStores: [(URL, (URL) throws -> Void)] = [
            (OneClock.savedTimesURL(dataRoot: root), { _ = try OneClock.readSavedTimes(at: $0) }),
            (root.appendingPathComponent("providers/active.json"), { _ = try ProviderRouter.loadActiveProviderStateChecked(at: $0) }),
            (root.appendingPathComponent("providers/surfaces.json"), {
                _ = try ProviderRouter.loadSurfacePreferencesChecked(at: $0)
            }),
            (root.appendingPathComponent("notifications/push_tokens.json"), { _ = try MacSyncMobileNotificationRelay.readObjectStore($0) }),
            (ConnectorOAuthRegistry.connectorRegistryPath(root: root), { _ = try ConnectorOAuthRegistry.readRegistry(at: $0) }),
        ]
        var foundStore = false
        var ownerFailures: [(path: String, detail: String)] = []
        for (path, read) in checkedStores {
            do {
                try read(path)
                foundStore = foundStore || FileManager.default.fileExists(atPath: path.path)
            } catch { ownerFailures.append((path.path, error.localizedDescription)) }
        }

        let workspacePath = ConnectorRegistryActions.workspaceRegistryPath(root: root)
        do {
            let raw = try JSONValue.parse(Data(contentsOf: workspacePath))
            _ = try ConnectorRegistryActions.decodeWorkspaces(raw, at: workspacePath)
            foundStore = true
        } catch let error as CocoaError where error.isFileAbsent {
        } catch { ownerFailures.append((workspacePath.path, error.localizedDescription)) }

        var malformed: [String] = []
        var wrongShape: [String] = []
        for relativePath in Self.arrayPaths {
            let path = root.appendingPathComponent(relativePath)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            foundStore = true
            do {
                let value = try JSONValue.parse(Data(contentsOf: path))
                guard case .array = value else {
                    wrongShape.append(relativePath)
                    continue
                }
            } catch {
                malformed.append(relativePath)
            }
        }
        let shapeFailures = malformed + wrongShape
        let invalid = ownerFailures.map(\.path) + shapeFailures
        if !invalid.isEmpty {
            var details = ["\(invalid.count) runtime JSON store(s) failed validation."]
            details += ownerFailures.map { "\($0.path): \($0.detail)" }
            if !shapeFailures.isEmpty {
                details.append("Malformed or wrong-shaped: \(shapeFailures.joined(separator: ", "))")
            }
            return CheckResult(source: invalid.joined(separator: ", "),
                id: id,
                title: title,
                status: "fail",
                detail: details.joined(separator: "\n"),
                harm: "The app may be unable to use affected saved settings or scheduled work."
            )
        }
        guard foundStore else {
            return CheckResult(id: id, title: title, status: "not needed", detail: "No saved runtime JSON stores were found.")
        }
        return CheckResult(
            id: id,
            title: title,
            status: "ok",
            detail: "No invalid runtime JSON stores found."
        )
    }

    private static let arrayPaths = [
        "catalog/registry.json",
        "workflows/registry.json",
    ]
}
