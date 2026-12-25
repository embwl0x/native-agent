import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+RemoteNodes.swift` | Discover nodes and execute admitted remote-node requests |

struct RemoteNode: DoorThing {
    static let kind = "node"

    let id: String
    let name: String
    let host: String
    let port: Int
    let user: String
    let enabled: Bool
    let allowedExecutables: [String]
    let hostKeyFingerprint: String?
}

struct RemoteNodes: DoorAnswer {
    let nodes: [RemoteNode]
}

struct RemoteRun: DoorAnswer {
    let stdout: String
    let stderr: String
    let exitCode: Int
    let timedOut: Bool
    var detail: String?
    let nodeId: String
    let nodeName: String
    let executable: String
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
    let channelErrors: [String]?
    let startedAt: String
    let finishedAt: String
    let receiptId: String
    let commandDigest: String
    let hostKeyFingerprint: String
}

extension ToolDispatcher {
    func impl_remote_node_list() async throws -> JSONValue {
        let rows: [TrustedRemoteEffectNode]
        do { rows = try await TrustedRemoteEffectNodeStore(root: dataRoot).list() }
        catch TrustedRemoteEffectError.corruptStore { throw remoteNodeStoreRepair() }
        return try RemoteNodes(nodes: rows.map { node in
            RemoteNode(id: node.id, name: node.name, host: node.host, port: node.port, user: node.user, enabled: node.enabled,
                allowedExecutables: node.allowedExecutables, hostKeyFingerprint: node.hostKeyFingerprint)
        }).answer()
    }

    func impl_remote_node_execute(input: RemoteNodeExecuteArgs) async throws -> JSONValue {
        let nodeId = input.nodeID
        guard !nodeId.isEmpty else {
            throw AutonomyGateError.toolDenied(reason: "remote_node_execute requires node_id")
        }
        let executable = input.executable
        guard !executable.isEmpty else {
            throw AutonomyGateError.toolDenied(reason: "remote_node_execute requires an absolute executable")
        }
        let arguments = input.arguments ?? []
        let timeout = input.timeoutSeconds ?? 60
        do {
            let receipt = try await TrustedRemoteEffectNodeStore(root: dataRoot).execute(
                nodeId: nodeId,
                executable: executable,
                arguments: arguments,
                timeoutSeconds: timeout
            )
            let verdict = receipt.verdict
            var run = RemoteRun(stdout: receipt.stdout, stderr: receipt.stderr, exitCode: Int(receipt.exitCode), timedOut: receipt.timedOut,
                nodeId: receipt.nodeId, nodeName: receipt.nodeName, executable: receipt.executable, stdoutTruncated: receipt.stdoutTruncated,
                stderrTruncated: receipt.stderrTruncated, channelErrors: receipt.channelErrors, startedAt: receipt.startedAt,
                finishedAt: receipt.finishedAt, receiptId: receipt.id, commandDigest: receipt.commandDigest, hostKeyFingerprint: receipt.hostKeyFingerprint)
            var output: [String: JSONValue] = [:]
            switch verdict {
            case .cancelled:
                output["effects"] = .string("unknown")
                run.detail = """
                    Local SSH was stopped. The remote command may still have taken effect; inspect the retained output and remote state before \
                    another execution.
                    """
            case .timeout:
                output["effects"] = .string("unknown")
                run.detail = "Local SSH reached its deadline. Inspect retained output and remote state before another execution."
            case .unknown:
                output["result_class"] = .string(verdict.rawValue)
                output["execution"] = .string("executed")
                output["effects"] = .string("unknown")
                run.detail = "Local SSH exchange was incomplete. Inspect retained output and remote state before another execution."
            default:
                break
            }
            return try run.answer(status: verdict == .succeeded ? "completed" : verdict.receipt.status, output)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as TrustedRemoteEffectError {
            switch error {
            case .corruptStore:
                throw remoteNodeStoreRepair()
            case .transport:
                throw ToolFailureError(error.localizedDescription, effects: .unknown)
            default:
                throw AutonomyGateError.toolDenied(reason: error.localizedDescription)
            }
        }
    }

    private func remoteNodeStoreRepair() -> ToolFailureError {
        let directory = dataRoot.appendingPathComponent("mac_control", isDirectory: true)
        let path = directory.appendingPathComponent("trusted_remote_nodes.json")
        let instruction = "In Finder, use Go to Folder to open \(directory.path). The user must preserve the damaged trusted_remote_nodes.json and restore a verified copy or redeclare the nodes they trust."
        return ToolFailureError("The saved trusted-node declaration is unreadable. Remote execution is disabled until the user restores it.",
            effects: .none, owner: path.path, tap: "Finder → Go → Go to Folder", personDecides: true,
            code: "remote_node_store_corrupt", status: .refused, instruction: instruction)
    }
}
