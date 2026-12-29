import Darwin
import NativeAgentCore
import PersistenceCore
import Foundation
// Blueprint: | `AgentHostConfigWriter+Environment.swift` | Host environment-file creation, ownership checks and removal. |

extension AgentHostConfigWriter {
    static func ensureEnvironment(configuration: AgentHostConfigWriter.Operation, path: String, descriptorPath: String, peerID: String,
                                  secret: String) throws -> Bool {
        let expected = environmentData(descriptorPath: descriptorPath, peerID: peerID, secret: secret)
        var info = stat()
        let status = unsafe lstat(path, &info)
        if status != 0, errno == ENOENT {
            switch configuration.mode {
            case .verifyExisting: throw Failure.unparsable("missing environment file \(path); reconnect this host")
            case .checkProposed: return false
            case .write:
                let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try replaceAtomically(path: path, data: expected, unchangedSince: nil)
                return true
            }
        }
        guard status == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw Failure.unreadable("it is not a regular file owned by you")
        }
        guard configuration.mode != .checkProposed else { throw Failure.entryExists(path) }
        guard configuration.mode != .write || configuration.repairingPeer == peerID else { throw Failure.changedUnderneath }
        let (current, identity) = try read(path: path)
        guard FileIdentity(info) == identity else { throw Failure.changedUnderneath }
        if info.st_mode & 0o7777 == 0o600, current == expected { return false }
        guard configuration.mode == .write else {
            let issue = current == expected ? "needs mode 0600" : "does not match this contact"
            throw ToolFailureError("The environment file at \(path) \(issue). Connect again to repair it.", effects: .none,
                owner: path, nextCall: ToolFailureError.call("app", ["action": .string("agent.connect"),
                    "args": .object(["name": .string("peer:" + peerID)])]))
        }
        try replaceAtomically(path: path, data: expected, unchangedSince: identity, original: current)
        return true
    }

    private static func environmentData(descriptorPath: String, peerID: String, secret: String) -> Data {
        let values = [(AgentHostDirectory.bridgeDescriptorVariable, descriptorPath),
                      (AgentHostDirectory.peerIDVariable, peerID), (AgentHostDirectory.peerSecretVariable, secret)]
        return Data((values.map { $0.0 + "=" + AgentHostDirectory.shellQuoted($0.1) }.joined(separator: "\n") + "\n").utf8)
    }

    static func removeEnvironment(path: String, peerID: String) throws -> Outcome {
        var info = stat()
        if unsafe lstat(path, &info) != 0, errno == ENOENT {
            return Outcome(path: path, backupPath: nil, removed: true)
        }
        let (data, identity) = try read(path: path)
        let ownership = AgentHostDirectory.peerIDVariable + "=" + AgentHostDirectory.shellQuoted(peerID)
        guard String(decoding: data, as: UTF8.self).split(separator: "\n").contains(Substring(ownership)),
              unsafe lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, FileIdentity(info) == identity else {
            throw Failure.changedUnderneath
        }
        try FileManager.default.removeItem(atPath: path)
        return Outcome(path: path, backupPath: nil, removed: true)
    }
}
