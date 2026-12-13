import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+RemoteNodes.swift` | Discover nodes and execute admitted remote-node requests |

extension ToolDispatcher {
    func impl_remote_node_list() async throws -> JSONValue {
        let rows: [TrustedRemoteEffectNode]
        do { rows = try await TrustedRemoteEffectNodeStore(root: dataRoot).list() }
        catch TrustedRemoteEffectError.corruptStore { throw remoteNodeStoreRepair() }
        return .object([
            "status": .string("ok"),
            "authority": .string("MacControl trusted remote effect nodes; no remote mind, memory, or scheduler"),
            "nodes": .array(rows.map { node in
                .object([
                    "id": .string(node.id),
                    "name": .string(node.name),
                    "host": .string(node.host),
                    "port": .int(Int64(node.port)),
                    "user": .string(node.user),
                    "enabled": .bool(node.enabled),
                    "host_key_fingerprint": node.hostKeyFingerprint.map(JSONValue.string) ?? .null,
                    "allowed_executables": .array(node.allowedExecutables.map(JSONValue.string)),
                ])
            }),
        ])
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
            var output: [String: JSONValue] = [
                "status": .string(verdict == .succeeded ? "completed" : verdict.receipt.status),
                "receipt_id": .string(receipt.id),
                "node_id": .string(receipt.nodeId),
                "node_name": .string(receipt.nodeName),
                "command_digest": .string(receipt.commandDigest),
                "executable": .string(receipt.executable),
                "exit_code": .int(Int64(receipt.exitCode)),
                "stdout": .string(receipt.stdout),
                "stderr": .string(receipt.stderr),
                "stdout_truncated": .bool(receipt.stdoutTruncated),
                "stderr_truncated": .bool(receipt.stderrTruncated),
                "timed_out": .bool(receipt.timedOut),
                "host_key_fingerprint": .string(receipt.hostKeyFingerprint),
                "started_at": .string(receipt.startedAt),
                "finished_at": .string(receipt.finishedAt),
            ]
            if let errors = receipt.channelErrors { output["channel_errors"] = .array(errors.map(JSONValue.string)) }
            switch verdict {
            case .cancelled:
                output["effects"] = .string("unknown")
                output["detail"] = .string("""
                    Local SSH was stopped. The remote command may still have taken effect; inspect the retained output and remote state before \
                    another execution.
                    """)
            case .timeout:
                output["effects"] = .string("unknown")
                output["detail"] = .string("Local SSH reached its deadline. Inspect retained output and remote state before another execution.")
            case .unknown:
                output["result_class"] = .string(verdict.rawValue)
                output["execution"] = .string("executed")
                output["effects"] = .string("unknown")
                output["detail"] = .string("Local SSH exchange was incomplete. Inspect retained output and remote state before another execution.")
            default:
                break
            }
            return .object(output)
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
