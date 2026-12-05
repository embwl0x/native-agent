import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import MacNerves
// Blueprint: | `SwiftToolDispatcher+FileMutations.swift` | Checked writes, copies, moves and Trash |

extension SwiftToolDispatcher {
    func dispatchNormalizedFileMutation(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMutationArgs,
        surface: String) async throws -> JSONValue {
        if try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
            return try await impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: input.wire,
                surface: surface)
        }
        do {
            return try await impl_trusted_file_mutation(turn: turn, invocation: invocation, tool: tool, input: input)
        } catch {
            guard let need = fileOpsNeedEnvelope(invocation: invocation,
                tool: tool, mode: .write, path: input.path, error: error
            ) else { throw error }
            return need
        }
    }

    func impl_trusted_file_mutation(turn: Turn, invocation: ChatToolInvocation, tool: String, input: some FileMutationArgs) async throws -> JSONValue {
        try await trustedFileMutation(turn: turn, invocation: invocation, tool: tool, path: input.path,
                                      destination: input.destinationForAdmission, wire: input.wire)
    }

    func impl_trusted_file_mutation(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue],
                                    attachment: (filename: String, data: Data)) async throws -> JSONValue {
        try await trustedFileMutation(turn: turn, invocation: invocation, tool: tool, path: requireString(input, "path"),
                                      destination: nil, wire: input, attachment: attachment)
    }

    private func trustedFileMutation(turn: Turn, invocation: ChatToolInvocation, tool: String, path: String, destination: String?,
                                     wire: [String: JSONValue], attachment: (filename: String, data: Data)? = nil) async throws -> JSONValue {
        let roots = try await trustedWorkspaceRoots()
        let url = try await resolveTrustedFilePath(turn: turn, path, write: true, trustedRoots: roots)
        if let destination {
            _ = try await resolveTrustedFilePath(turn: turn, destination, write: true, trustedRoots: roots)
        }
        let ctx = ConnectorActionContext(
            repoRoot: nil,
            fileAccess: [
                "mode": .string("workspace"),
                "sandbox": .string("workspace"),
            ],
            dataRoot: dataRoot,
            extraAllowedRoots: roots,
            personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot),
            workspaceRoot: NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot),
            turn: turn, readOptions: .init(metadataOnly: invocation.metadataOnly, imageSink: invocation.imageSink)
        )
        if let attachment {
            var attachmentInput = wire
            attachmentInput["path"] = .string(url.path)
            return LocalConnectorActions.saveAttachment(attachment, input: attachmentInput, ctx: ctx)
        }
        guard let result = LocalConnectorActions.fileSystemDefault.run(
            tool,
            input: wire,
            ctx: ctx
        ) else {
            throw AutonomyGateError.toolDenied(
                reason: "SwiftToolDispatcher: \(tool) has no Swift local connector implementation"
            )
        }
        return result
    }
}
