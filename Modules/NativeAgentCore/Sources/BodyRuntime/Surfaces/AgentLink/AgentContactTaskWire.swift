import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import NativeAgentCore
import PersistenceCore
import Darwin
import CoreFoundation
import CryptoKit
import SQLite3
// Blueprint: | `AgentContactTaskWire.swift` | A2A wire projection of retained task and stream facts |
extension NativeAgentA2AWire {
    static func project(_ task: AgentContactTask, version: String, held: Bool = false, heldError: String? = nil) throws -> [String: Any] {
        try project(Self.task(task, version: version, held: held, heldError: heldError), version: version)
    }
    static func project(_ object: [String: Any], version: String) throws -> [String: Any] {
        guard version == "1.0" else {
            var object = object
            if let parts = object["parts"] as? [[String: Any]] {
                object["parts"] = try parts.map { part in
                    guard part["kind"] as? String == "data" else { return part }
                    var canonical = part; canonical.removeValue(forKey: "kind")
                    guard let projected = try AgentA2AWire.wirePart(JSONValue(fromFoundation: canonical), version: "0.3").foundationObject as? [String: Any] else {
                        throw AgentA2AWire.WireError.invalid("projected data part must be an object")
                    }
                    return projected
                }
            }
            if let artifacts = object["artifacts"] as? [[String: Any]] { object["artifacts"] = try artifacts.map { try project($0, version: version) } }
            if let artifact = object["artifact"] as? [String: Any] { object["artifact"] = try project(artifact, version: version) }
            return object
        }
        guard let projected = try AgentA2AWire.canonicalObject(JSONValue(fromFoundation: object)).foundationObject as? [String: Any] else {
            throw AgentA2AWire.WireError.invalid("projected task or update must be an object")
        }
        return projected
    }
    static func task(_ task: AgentContactTask, version: String, held: Bool = false, heldError: String? = nil) -> [String: Any] {
        var result: [String: Any] = ["kind": "task", "id": task.id, "contextId": task.context, "status": status(task, version: version, held: held, heldError: heldError)]
        let parts = task.parts.isEmpty ? (task.text.isEmpty ? [] : [AgentContactPart.text(task.text)]) : task.parts
        var artifacts: [[String: Any]] = task.replyArtifacts(parts).map { ["artifactId": $0.id, "parts": $0.parts.map(\.wire03)] }
        artifacts += (task.delegatedCompletions ?? [:]).sorted { $0.key < $1.key }.map {
            ["artifactId": $0.key, "parts": [$0.value.wire03]]
        }
        if !artifacts.isEmpty { result["artifacts"] = artifacts }
        return result
    }
    private static func readDoor(_ version: String) -> String { version == "1.0" ? "GetTask" : "tasks/get" }

    static func read(_ taskID: String, version: String) -> AgentReplyRead? {
        guard let id = locator(taskID) else { return nil }
        return AgentReplyRead(door: readDoor(version), session: id.context, request: id.request)
    }

    static func status(_ task: AgentContactTask, version: String, held: Bool = false, heldError: String? = nil) -> [String: Any] {
        var status: [String: Any] = ["state": task.state.a2aState,
            "timestamp": NativeTimestampFormat.plainZulu(task.updated)]
        var detail = [task.detail, task.replyRecovery?.detail].compactMap { $0 }.joined(separator: "\n")
        let pending = task.state.terminal ? nil : read(task.id, version: version)
        if let pending { detail = pending.pending(held: held, detail: detail.isEmpty ? nil : detail) }
        var metadata: [String: Any] = [:]
        metadata["read_with"] = (pending ?? task.answeringRead(door: readDoor(version)))?.call
        if let heldError {
            detail += (detail.isEmpty ? "" : "\n") + "I couldn't save or collect held answers. " + heldError
            metadata["held"] = false
            metadata["held_error"] = heldError
        }
        if let recovery = task.replyRecovery {
            metadata["reply_recovery"] = ["source": recovery.source, "detail": recovery.detail]
        }
        if let failure = task.failure, let data = try? JSONEncoder().encode(failure) {
            metadata["provider_failure"] = try? JSONSerialization.jsonObject(with: data)
        }
        if !detail.isEmpty || !metadata.isEmpty {
            var message: [String: Any] = ["kind": "message", "role": "agent", "messageId": task.id + "-status",
                "taskId": task.id, "contextId": task.context, "parts": [["kind": "text", "text": detail]]]
            if !metadata.isEmpty { message["metadata"] = metadata }
            status["message"] = message
        }
        return status
    }
    public static func event(_ event: AgentContactEvent, id: Any, version: String = "0.3") -> [String: Any] {
        let payload = update(event, version: version)
        if version == "1.0" {
            let key: String
            switch event {
            case .snapshot: key = "task"
            case .status: key = "statusUpdate"
            case .artifact: key = "artifactUpdate"
            }
            do {
                return result(id, [key: try project(payload, version: version)])
            } catch { return Self.error(id, -32603, "The task update could not be encoded") }
        }
        return result(id, payload)
    }

    private static func update(_ event: AgentContactEvent, version: String) -> [String: Any] {
        switch event {
        case .snapshot(let task): return Self.task(task, version: version)
        case .status(let task, let final):
            return ["kind": "status-update", "taskId": task.id, "contextId": task.context, "status": status(task, version: version), "final": final]
        case .artifact(let task, let artifactID, let parts, let append, let last):
            let object: [String: Any] = ["kind": "artifact-update", "taskId": task.id, "contextId": task.context,
                "artifact": ["artifactId": artifactID, "parts": parts.map(\.wire03)], "append": append, "lastChunk": last]
            return object
        }
    }
}
