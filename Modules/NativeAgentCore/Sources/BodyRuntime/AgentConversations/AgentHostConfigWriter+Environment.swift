import Darwin
import Foundation
// Blueprint: | `AgentHostConfigWriter+Environment.swift` | Host environment-file creation, ownership checks and removal. |

extension AgentHostConfigWriter {
    static func writeEnvironment(configuration: AgentHostConfigWriter.Operation, path: String, descriptorPath: String, peerID: String,
        secret: String) throws -> Outcome {
        if configuration.checking != nil {
            let expected = environmentData(descriptorPath: descriptorPath, peerID: peerID, secret: secret)
            if FileManager.default.fileExists(atPath: path) {
                guard configuration.checking == true, try read(path: path).0 == expected else { throw Failure.entryExists(path) }
            } else if configuration.checking == true { throw Failure.unparsable("missing environment file \(path); reconnect this host") }
            return .init(path: path, backupPath: nil, removed: false)
        }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Create-exclusive and 0600 from the first byte; never replace an existing file.
        try replaceAtomically(path: path, data: environmentData(descriptorPath: descriptorPath, peerID: peerID, secret: secret), unchangedSince: nil)
        return Outcome(path: path, backupPath: nil, removed: false)
    }

    static func ensureEnvironment(configuration: AgentHostConfigWriter.Operation, path: String, descriptorPath: String, peerID: String,
        secret: String) throws -> Bool {
        var info = stat()
        if unsafe lstat(path, &info) != 0, errno == ENOENT {
            _ = try writeEnvironment(configuration: configuration, path: path, descriptorPath: descriptorPath, peerID: peerID, secret: secret)
            return true
        }
        guard unsafe lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw Failure.unreadable("it is not a regular file owned by you")
        }
        let identity = FileIdentity(info)
        let expected = environmentData(descriptorPath: descriptorPath, peerID: peerID, secret: secret)
        let (current, readIdentity) = try read(path: path)
        guard readIdentity == identity else { throw Failure.changedUnderneath }
        if info.st_mode & 0o7777 == 0o600 {
            if current == expected { return false }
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
