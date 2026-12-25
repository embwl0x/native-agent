import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `SecurityCenter+Attachments.swift` | Trust-fenced outgoing attachment admission and descriptor reads |

extension SecurityCenter {
    @concurrent package static func outgoingAttachment(_ raw: String, dataRoot: URL, maximumBytes: Int, turn: Turn?) async throws -> (file: URL, bytes: Data) {
        let file: URL
        switch await fencedAttachment(raw, dataRoot: dataRoot, turn: turn) {
        case .success(let admitted): file = admitted
        case .failure(let refusal):
            throw ToolFailureError(refusal.detail, argumentPath: "files", effects: .none)
        }
        let handle: FileHandle
        do { handle = try FileSystemActions.openRegularReadHandle(file) }
        catch { throw ToolFailureError("The attachment could not be opened as a regular file. Nothing was sent.", argumentPath: "files", effects: .none) }
        defer { try? handle.close() }
        var bytes = Data()
        do {
            while true {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: min(65536, maximumBytes - bytes.count + 1)) ?? Data()
                if chunk.isEmpty { break }
                guard chunk.count <= maximumBytes - bytes.count else {
                    throw ToolFailureError("Attachments exceed the 8 MiB total limit. Nothing was sent.", argumentPath: "files", effects: .none)
                }
                bytes.append(chunk)
            }
        } catch let failure as ToolFailureError { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailureError("The attachment could not be read completely. Nothing was sent.", argumentPath: "files", effects: .none) }
        guard !bytes.isEmpty else {
            throw ToolFailureError(
                "An attachment is empty (possibly still being written). Nothing was sent; wait for the completed file.", argumentPath: "files", effects: .none)
        }
        let text = bytes.contains(0) ? nil : String(data: bytes, encoding: .utf8)
        let unsafeContent = text.map { ContextSecretContentPolicy.redactedFragment($0) != $0 }
            ?? ContextSecretContentPolicy.containsLiteralSecretLikeContent(String(decoding: bytes, as: UTF8.self))
        guard !unsafeContent,
              ContextSecretContentPolicy.redactedFragment(file.lastPathComponent) == file.lastPathComponent else {
            throw ToolFailureError("""
                An attachment contains credential-shaped content or a secret-bearing filename. Nothing was sent; create a safe export \
                without secrets.
                """, argumentPath: "files", effects: .none)
        }
        return (file, bytes)
    }

    public struct AttachmentRefusal: Error { public let reason: String; public let detail: String }
    @concurrent public static func fencedAttachment(_ raw: String, dataRoot: URL, turn: Turn?) async -> Result<URL, AttachmentRefusal> {
        let file = NativeAgentWorkspaceRoot.resolveFileMutationPath(raw, dataRoot: dataRoot)
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            return .failure(.init(reason: "attachment_missing",
                detail: "No regular file is at \(file.path). Check the path with app files.list, then try again."))
        }
        if let refusal = await readRefusal(file, dataRoot: dataRoot, turn: turn) { return .failure(refusal) }
        return .success(file)
    }

    @concurrent static func readRefusal(_ file: URL, dataRoot: URL, turn: Turn?) async -> AttachmentRefusal? {
        guard !connectorPathIsSensitiveData(file, dataRoot: dataRoot, turn: turn) else {
            return .init(reason: "path_not_allowed", detail: FileSystemActions.sensitiveReadRefusal(file))
        }
        guard let policy = try? await TrustCenter(dataRoot: dataRoot).loadTrustPolicyChecked() else {
            return .init(reason: "trust_mode_unreadable",
                detail: "The saved Trust policy could not be read, so no file was attached. The user can check Trust.")
        }
        if PermissionLaw.posture(policy, turn: turn) == .fullMac { return nil }
        guard isInsideTrustedWorkspace(file, policy: policy, dataRoot: dataRoot) else {
            return .init(reason: "attachment_outside_workspace",
                detail: "\(file.path) is outside your Trust workspace folders, the same fence app files.read keeps. "
                + "Ask the user to attach it themselves, or to add its folder to the workspace roots in Trust.")
        }
        return nil
    }
}
