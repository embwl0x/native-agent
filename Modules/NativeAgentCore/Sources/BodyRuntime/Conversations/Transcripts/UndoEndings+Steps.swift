import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `UndoEndings+Steps.swift` | Each inverse travels to its own transcript step, resolved by opaque receipt within this root, including the interval before its row commits |

extension UndoEndings {
    struct Held: Sendable {
        let session: String
        let step: UndoStep
        let ending: UndoEnding?
    }

    private static let running = Mutex<Set<String>>([])

    private static func prefix(_ session: String) -> String { String(SHA256Hex.of(utf8: session).prefix(8)) }

    static func claim(_ step: UndoStep, root: URL) -> Bool {
        running.withLock { $0.insert(root.standardizedFileURL.path + "/" + step.id).inserted }
    }

    static func release(_ step: UndoStep, root: URL) {
        _ = running.withLock { $0.remove(root.standardizedFileURL.path + "/" + step.id) }
    }

    static func remember(_ result: inout JSONValue, action: String, session: String?, root: URL, turn: Turn) -> JSONValue? {
        guard case .object(var fields) = result else { return nil }
        let previous = fields.removeValue(forKey: "_before")?.stringValue
        let identity = fields.removeValue(forKey: "trash_identity")?.stringValue
        defer {
            if action == "make.remove" {
                fields["trash_path"] = nil
                fields["path"] = nil
            }
            result = .object(fields)
        }
        guard let holder = turn[TurnUndo.self], let session, NativeAgentChatSessionID.normalizedPathComponent(session) == session,
              (fields["undo_unavailable"] ?? .null) == .null, ChatToolOutcome.outputLooksSuccessful(result),
              !ChatToolOutcome.isWaitingOnPerson(result), fields["execution"] != .string("not_run") else { return nil }
        let id = prefix(session) + String(SHA256Hex.of(utf8: UUID().uuidString).prefix(24))
        let step: UndoStep
        switch action {
        case "files.trash", "make.remove":
            guard let before = fields["path"]?.stringValue else { return nil }
            guard let identity, let after = fields["trash_path"]?.stringValue,
                  ChatSecretRedactor.redactText(before) == before, ChatSecretRedactor.redactText(after) == after else {
                fields["undo_unavailable"] = .string("I couldn't verify the item in the Trash.")
                return nil
            }
            step = UndoStep(id: id, action: action, subject: fields["ref"]?.stringValue ?? "file", before: before, after: after,
                            identity: identity, name: fields["name"]?.stringValue.map { ChatSecretRedactor.redactText($0) },
                            versions: fields["version_count"]?.exactIntegerValue)
        case "layout.write":
            guard let previous, let after = fields["version"]?.stringValue else { return nil }
            step = UndoStep(id: id, action: action, subject: "layout", before: previous, after: after)
        case "agent.recipe_write":
            guard let previous, let host = fields["host"]?.stringValue, let version = fields["recipe_version"]?.scalarText,
                  let digest = fields["host_digest"]?.stringValue else { return nil }
            step = UndoStep(id: id, action: action, subject: host, before: previous, after: version + "@" + digest)
        case "setting.set":
            guard fields["changed"] == .bool(true), let setting = fields["setting"]?.stringValue,
                  let old = fields["old_value"], old != .null, let new = fields["new_value"] else { return nil }
            var original = old
            if let saved = fields["saved_before"], let written = fields["saved_after"] {
                var proof: [String: JSONValue] = ["setting_value": old, "saved_before": saved, "saved_after": written]
                proof["chat_access_before"] = fields["chat_access_before"]
                proof["chat_access_after"] = fields["chat_access_after"]
                original = .object(proof)
            }
            guard original != new, ChatSecretRedactor.redactValue(original) == original, ChatSecretRedactor.redactValue(new) == new,
                  let before = try? original.serialize(pretty: false), let after = try? new.serialize(pretty: false) else { return nil }
            step = UndoStep(id: id, action: action, subject: setting, before: before, after: after)
        default: return nil
        }
        let key = DataRootPaths.liveTranscript(session, in: root).path
        holder.pending.withLock { $0[key, default: []].append((step, nil)) }
        return .object(["action": .string("undo"), "args": .object(["receipt": .string(id)])])
    }

    static func attach(_ ids: [String], to metadata: inout [String: JSONValue], session: String, root: URL, turn: Turn) throws {
        guard !ids.isEmpty, let holder = turn[TurnUndo.self] else { return }
        let key = DataRootPaths.liveTranscript(session, in: root).path
        let steps = holder.pending.withLock { held in ids.compactMap { id in held[key]?.first { $0.step.id == id }?.step } }
        if !steps.isEmpty { metadata["undoSteps"] = try JSONValue.fromEncodable(steps) }
    }

    @concurrent static func steps(named: String?, session: String, root: URL, turn: Turn) async throws -> [Held] {
        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return [] }
        let owner: String
        if let named, !named.hasPrefix(prefix(session)) {
            guard !turn.untrustedSteering, named.count == 32 else { return [] }
            let files = try ChatSessionRetention.transcriptFiles(dataRoot: root, archived: [:])
            let matches = files.map(\.0).filter { named.hasPrefix(prefix($0)) }
            guard matches.count == 1, let match = matches.first,
                  NativeAgentChatSessionID.normalizedPathComponent(match) == match else { return [] }
            owner = match
        } else { owner = session }
        let path = DataRootPaths.liveTranscript(owner, in: root)
        let held = turn[TurnUndo.self]?.pending.withLock { $0[path.path] ?? [] } ?? []
        var found: [Held] = []
        func collect(_ step: UndoStep, _ ending: UndoEnding?) {
            guard owner == session || step.trashed, named == nil || named == step.id,
                  named != nil || ending == nil || ending?.outcome == .unknown else { return }
            found.append(Held(session: owner, step: step, ending: ending))
        }
        for item in held.reversed() { collect(item.step, item.ending) }
        if named != nil, !found.isEmpty { return found }
        let read = try await StandingTranscripts.saved(at: path)
        for row in read.rows.reversed() where row.role == "tool" {
            guard let meta = try row.opened()["metadata"]?.objectValue, let steps = meta["undoSteps"]?.arrayValue else { continue }
            for saved in steps.reversed() {
                guard let step = try? saved.decoded(as: UndoStep.self) else { continue }
                if let savedEnding = meta[UndoEnding.key]?.objectValue?[step.id] {
                    guard let ending = try? savedEnding.decoded(as: UndoEnding.self) else { continue }
                    collect(step, ending)
                } else { collect(step, nil) }
            }
            if named != nil, !found.isEmpty { break }
        }
        return found
    }
}
