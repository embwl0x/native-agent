import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `SlackSessionStore.swift` | `SlackSessionStore` struct; `activeSessionId`, `ensureSessionRow` |

enum SlackSessionStorageError: Error, LocalizedError {
    case unavailable

    var errorDescription: String? {
        "Slack conversation storage is unavailable. Repair or restore session_map.json before retrying; existing bindings have been preserved."
    }
}

struct SlackSessionStore: Sendable {
    let dataRoot: URL

    init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    func activeSessionId(for inbound: SlackInboundMessage) async throws -> String {
        let resolved = try await DurableFiles.withFileLock(sessionMapPath) {
            var root = try loadSessionMap()
            guard case .object(var sessions)? = root["sessions"] else {
                throw SlackSessionStorageError.unavailable
            }
            var archivedThreads: [String: JSONValue] = [:]
            if case .object(let archived)? = root["archivedThreads"] { archivedThreads = archived }
            var entry: [String: JSONValue] = [:]
            if case .object(let existing)? = sessions[inbound.sessionKey] {
                entry = existing
            } else if case .object(let archived)? = archivedThreads.removeValue(forKey: inbound.sessionKey) {
                entry = archived
            }
            let now = Date()
            let stamp = NativeTimestampFormat.fractionalZulu(now)
            let resolved: String
            if case .string(let existing)? = entry["activeSessionId"] {
                resolved = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let minted = UUID().uuidString
                if entry["createdAt"] == nil { entry["createdAt"] = .string(stamp) }
                entry["activeSessionId"] = .string(minted)
                entry["teamId"] = .string(inbound.teamId)
                entry["channelId"] = .string(inbound.channelId)
                entry["userId"] = .string(inbound.userId)
                resolved = minted
            }
            entry["updatedAt"] = .string(stamp)
            sessions[inbound.sessionKey] = .object(entry)
            Self.retainThreadBindings(sessions: &sessions, archived: &archivedThreads, currentKeys: [inbound.sessionKey], now: now)
            root["sessions"] = .object(sessions)
            root["archivedThreads"] = .object(archivedThreads)
            try await DurableFiles.writeJSON(.object(root), to: sessionMapPath)
            return resolved
        }
        try await ensureSessionRow(id: resolved, inbound: inbound)
        return resolved
    }

    private func loadSessionMap() throws -> [String: JSONValue] {
        let quarantine = sessionMapPath.appendingPathExtension("damaged")
        let bytes: Data
        do {
            bytes = try Data(contentsOf: sessionMapPath)
        } catch CocoaError.fileReadNoSuchFile {
            guard !FileManager.default.fileExists(atPath: quarantine.path) else {
                throw SlackSessionStorageError.unavailable
            }
            return ["sessions": .object([:])]
        } catch {
            throw SlackSessionStorageError.unavailable
        }
        do {
            let value = try JSONDecoder().decode(JSONValue.self, from: bytes)
            guard case .object(let root) = value,
                  case .object(let sessions)? = root["sessions"] else {
                throw SlackSessionStorageError.unavailable
            }
            var bindings = Array(sessions)
            if let value = root["archivedThreads"] {
                guard case .object(let archived) = value,
                      archived.keys.allSatisfy({ $0.hasPrefix("thread:") }) else {
                    throw SlackSessionStorageError.unavailable
                }
                bindings.append(contentsOf: archived)
            }
            for (key, value) in bindings {
                guard !key.isEmpty, case .object(let entry) = value,
                      case .string(let id)? = entry["activeSessionId"],
                      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SlackSessionStorageError.unavailable
                }
                for field in ["teamId", "channelId", "userId", "createdAt", "updatedAt"] {
                    if let value = entry[field] {
                        guard case .string = value else { throw SlackSessionStorageError.unavailable }
                    }
                }
            }
            return root
        } catch {
            if !FileManager.default.fileExists(atPath: quarantine.path) {
                try? FileManager.default.copyItem(at: sessionMapPath, to: quarantine)
            }
            throw SlackSessionStorageError.unavailable
        }
    }

    private static func retainThreadBindings(
        sessions: inout [String: JSONValue],
        archived: inout [String: JSONValue],
        currentKeys: Set<String>,
        now: Date
    ) {
        func updatedAt(_ value: JSONValue) -> Date {
            guard case .object(let entry) = value,
                  case .string(let stamp)? = entry["updatedAt"] ?? entry["createdAt"] else {
                return .distantPast
            }
            return NativeTimestampFormat.parseISO8601FractionalFirst(stamp) ?? .distantPast
        }
        let threads = sessions.filter { $0.key.hasPrefix("thread:") }
            .sorted {
                if currentKeys.contains($0.key) != currentKeys.contains($1.key) {
                    return currentKeys.contains($0.key)
                }
                let lhs = updatedAt($0.value), rhs = updatedAt($1.value)
                return lhs == rhs ? $0.key < $1.key : lhs > rhs
            }
        let cutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
        for (offset, binding) in threads.enumerated() {
            if offset >= 200 || updatedAt(binding.value) < cutoff {
                archived[binding.key] = binding.value
                sessions.removeValue(forKey: binding.key)
            }
        }
    }

    private enum Title: String {
        case direct = "Slack DM ", thread = "Slack Thread ", group = "Slack MPIM ", channel = "Slack "
    }

    static func isGeneratedTitle(_ title: String, sourceKey: String?) -> Bool {
        let key = (sourceKey ?? "").split(separator: ":")
        guard key.count >= 3, key[0] == "conversation" || key[0] == "thread" else { return false }
        let channel = String(key[2])
        if channel.hasPrefix("D"), title.hasPrefix(Title.direct.rawValue), title.count > Title.direct.rawValue.count { return true }
        if key[0] == "thread" { return title == Title.thread.rawValue + channel }
        return title == Title.channel.rawValue + channel || title == Title.group.rawValue + channel
    }

    private func ensureSessionRow(id: String, inbound: SlackInboundMessage) async throws {
        let kind: Title = inbound.isDirectMessage ? .direct : inbound.replyThreadTs != nil ? .thread
            : inbound.channelType == "mpim" ? .group : .channel
        let title = kind.rawValue + (inbound.isDirectMessage ? inbound.userId : inbound.channelId)
        try await ChatSessionIndexFile.ensureSession(
            id: id,
            title: title,
            source: "slack",
            sourceKey: inbound.sessionKey,
            kind: inbound.isDirectMessage ? .direct : .channel,
            dataRoot: dataRoot
        )
    }

    private var sessionMapPath: URL {
        dataRoot
            .appendingPathComponent("slack", isDirectory: true)
            .appendingPathComponent("session_map.json")
    }

}
