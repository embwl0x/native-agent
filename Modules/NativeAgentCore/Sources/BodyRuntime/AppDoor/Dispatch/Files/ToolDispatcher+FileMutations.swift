import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import MacNerves
// Blueprint: | `ToolDispatcher+FileMutations.swift` | Checked writes, copies, moves and Trash |

extension ToolDispatcher {
    static func mutateFile(_ context: ActionContext, _ input: some FileMutationArgs) async throws -> JSONValue {
        let client = context.client, turn = context.turn, invocation = context.invocation, tool = context.tool
        let destination = input.destinationForAdmission
        invocation[FileActions.Touch.self]?(turn.act, tool, .write, [input.path, destination].compactMap { $0 })
        if try await client.fullMacToolAccess(turn: turn, surface: context.surface).fileOpsAllowed {
            return try await client.impl_local_connector_tool(turn: turn, invocation: invocation, tool: tool, input: input.wire, surface: context.surface)
        }
        do {
            return try await client.trustedFileMutation(turn: turn, invocation: invocation, tool: tool, path: input.path,
                destination: destination, wire: input.wire)
        } catch {
            guard let need = client.fileOpsNeedEnvelope(invocation: invocation, mode: .write, path: input.path, error: error) else { throw error }
            return need
        }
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
            return try LocalConnectorActions.saveAttachment(attachment, input: attachmentInput, ctx: ctx)
        }
        guard let result = await LocalConnectorActions.fileSystemDefault.run(
            tool,
            input: wire,
            ctx: ctx
        ) else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher: \(tool) has no Swift local connector implementation"
            )
        }
        return result
    }
}
