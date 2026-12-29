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
import SenseCore
// Blueprint: | `AgentContactTaskCallbacks.swift` | Install and deliver each task callback in order, retaining its last state and failure. |
extension AgentContactTasks {
    func push(operation: String, owner: String, parameters: JSONValue) async throws -> JSONValue {
        guard let params = parameters.foundationObject as? [String: Any],
              let taskID = params["taskId"] as? String else { throw AgentContactPushConfig.invalid }
        var task = try get(taskID, owner: owner)
        switch operation {
        case "CreateTaskPushNotificationConfig":
            let config = try await AgentContactPushConfig.parse(parameters, taskID: taskID)
            task = try get(taskID, owner: owner)
            guard pushConfigs[taskID]?[config.id] == nil else {
                throw AgentContactFailure(code: -32602, message: "That push configuration already exists")
            }
            guard (pushConfigs[taskID]?.count ?? 0) < 8 else {
                throw AgentContactFailure(code: -32004, message: "Too many push notification configurations")
            }
            try config.keep()
            var callbacks = task.callbacks ?? [:]
            callbacks[config.id] = config.callback
            task.callbacks = callbacks
            try saveCallbacks(task)
            install(config, for: task)
            return try config.value
        case "GetTaskPushNotificationConfig":
            guard let id = params["id"] as? String, let config = pushConfigs[taskID]?[id] else { throw AgentContactFailure.missing }
            return try config.value
        case "DeleteTaskPushNotificationConfig":
            guard let id = params["id"] as? String, !id.isEmpty else { throw AgentContactPushConfig.invalid }
            task.callbacks?[id] = nil
            try saveCallbacks(task)
            if let config = pushConfigs[taskID]?.removeValue(forKey: id) { try AgentPeerCredentials.deleteSecret(account: config.account) }
            let key = taskID + ":" + id
            if let delivery = pushDeliveries.removeValue(forKey: key) {
                delivery.worker.cancel()
                await delivery.worker.value
            }
            return .object([:])
        case "ListTaskPushNotificationConfigs":
            let size: Int
            if let raw = params["pageSize"] {
                guard NativeAgentA2AWire.validHistoryLength(raw), let n = raw as? NSNumber,
                      (1...100).contains(n.intValue) else { throw AgentContactPushConfig.invalid }
                size = n.intValue
            } else { size = 50 }
            let cursor: String
            if let token = params["pageToken"] {
                guard let text = token as? String else { throw AgentContactPushConfig.invalid }
                cursor = text
            } else { cursor = "" }
            let configs = (pushConfigs[taskID]?.values.map { $0 } ?? []).sorted { $0.id < $1.id }
            guard cursor.isEmpty || configs.contains(where: { $0.id == cursor }) else { throw AgentContactPushConfig.invalid }
            let remaining = configs.filter { cursor.isEmpty || $0.id > cursor }
            let page = Array(remaining.prefix(size))
            return .object(["configs": .array(try page.map { try $0.value }),
                            "nextPageToken": .string(remaining.count > page.count ? (page.last?.id ?? "") : "")])
        default: throw AgentContactFailure(code: -32601, message: "Unknown push notification operation")
        }
    }
    func notifyPush(_ task: AgentContactTask, only owed: Set<String>? = nil) {
        guard bridgeIsActive else { return }
        do { guard try DataRootLife.isCurrent(task.lifeID, in: dataRoot) else { return } }
        catch { callbackFailed(task.id, "life", error); return }
        guard let configs = pushConfigs[task.id]?.filter({ owed?.contains($0.key) ?? true }), !configs.isEmpty else { return }
        var event: [String: Any] = ["taskId": task.id, "contextId": task.context,
                                    "status": ["state": task.state.rawValue]]
        if !task.state.terminal, let read = NativeAgentA2AWire.read(task.id, version: "1.0") {
            event["metadata"] = ["detail": read.pending(held: false), "read_with": read.call]
        }
        let payload: Data
        do {
            let canonical = try NativeAgentA2AWire.project(event, version: "1.0")
            payload = try JSONSerialization.data(withJSONObject: ["statusUpdate": canonical])
        } catch { callbackFailed(task.id, "encoding", error); return }
        for config in configs.values {
            let key = task.id + ":" + config.id
            let previous = pushDeliveries[key]
            let generation = UUID()
            pushDeliveries[key] = (generation, Task {
                defer {
                    if self.pushDeliveries[key]?.generation == generation {
                        self.pushDeliveries.removeValue(forKey: key)
                    }
                }
                await withTaskCancellationHandler {
                    await previous?.worker.value
                } onCancel: { previous?.worker.cancel() }
                guard self.bridgeIsActive, !Task.isCancelled, self.pushConfigs[task.id]?[config.id]?.generation == config.generation else { return }
                let failure: String?
                do { try await config.deliver(payload); failure = nil }
                catch { failure = error.localizedDescription }
                guard self.bridgeIsActive, !Task.isCancelled, self.pushConfigs[task.id]?[config.id]?.generation == config.generation else { return }
                self.recordCallback(task, config: config, failure: failure)
            })
        }
    }
    private func recordCallback(_ sent: AgentContactTask, config: AgentContactPushConfig, failure: String?) {
        do {
            var task = try records[sent.id]?.task ?? get(sent.id, owner: sent.owner)
            guard var callback = task.callbacks?[config.id], callback.account == config.account else { return }
            if failure == nil { callback.delivered = sent.state.rawValue }
            callback.failure = failure
            guard task.callbacks?[config.id] != callback else { return }
            task.callbacks?[config.id] = callback
            try retain(task)
            records[sent.id]?.task = task
            if failure == nil, sent.state.terminal { try AgentPeerCredentials.deleteSecret(account: config.account) }
        }
        catch { callbackFailed(sent.id, "outcome", error) }
    }
    private func install(_ config: AgentContactPushConfig, for task: AgentContactTask) {
        pushConfigs[task.id, default: [:]][config.id] = config
        if task.callbacks?[config.id]?.delivered != task.state.rawValue { notifyPush(task, only: [config.id]) }
    }
    private func saveCallbacks(_ task: AgentContactTask) throws {
        try retain(task)
        records[task.id]?.task = task
    }
    func restoreCallbacks(_ task: AgentContactTask) {
        guard bridgeIsActive else { return }
        do { guard try DataRootLife.isCurrent(task.lifeID, in: dataRoot) else { return } }
        catch { callbackFailed(task.id, "life", error); return }
        for (id, callback) in task.callbacks ?? [:] where pushConfigs[task.id]?[id] == nil {
            if task.state.terminal, callback.delivered == task.state.rawValue { continue }
            do {
                let config = try AgentContactPushConfig.restored(callback, id: id, taskId: task.id)
                install(config, for: task)
            } catch {
                recordRestorationFailure(task, id: id, account: callback.account, error: error)
            }
        }
    }

    private func recordRestorationFailure(_ sent: AgentContactTask, id: String, account: String, error: Error) {
        do {
            guard var task = try records[sent.id]?.task ?? retainedTask(id: sent.id, owner: sent.owner),
                  var callback = task.callbacks?[id], callback.account == account else { return }
            let cause = error.localizedDescription
            let failure = "Callback restoration failed: \(cause). Repair its Keychain entry, then read the task or activate the bridge to restore it."
            guard callback.failure != failure else { return }
            callback.failure = failure
            task.callbacks?[id] = callback
            try retain(task)
            records[task.id]?.task = task
        } catch {
            callbackFailed(sent.id, "restoration", error)
        }
    }

    private func callbackFailed(_ taskID: String, _ stage: String, _ error: Error) {
        nativeLog("Contact task %@: its callback %@ was not saved: %@", taskID, stage, error.localizedDescription)
    }
}
