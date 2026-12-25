import NativeAgentShared

import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `MemoryPolicyGate.swift` | `MemoryPolicyGate`: checked saved memory authority |

public enum MemoryPolicyGate {

    private static func policy(dataRoot: URL?) throws -> TrustMemoryPolicy {
        let root = dataRoot ?? PersistenceCore.defaultDataRoot()
        let snapshot = try TrustCenter(dataRoot: root).loadAuthorizationSnapshotChecked()
        return try TrustPolicy(policyObject: snapshot.policy).memoryPolicy ?? TrustMemoryPolicy()
    }

    public static func knowledgeGraphEnabled(dataRoot: URL? = nil) throws -> Bool {
        try policy(dataRoot: dataRoot).knowledge_graph_enabled
    }

    public static func knowledgeGraphFailure(dataRoot: URL) -> ToolFailureError? {
        do {
            if try knowledgeGraphEnabled(dataRoot: dataRoot) { return nil }
        } catch let failure as ToolFailureError { return failure }
        catch {
            return ToolFailureError("Memory settings could not be read: \(error.localizedDescription)", effects: .none,
                owner: "trust/policy.json", code: "trust_policy_unavailable",
                instruction: "Repair the saved policy, preserving its bytes.", recovery: .repair)
        }
        return ToolFailureError(knowledgeGraphOffMessage, effects: .none,
            owner: "Knowledge graph",
            nextCall: ToolFailureError.call("app", ["action": .string("setting.set"),
                "args": .object(["setting": .string("memories.knowledge_graph"), "value": .bool(true)])]),
            tap: "Settings ▸ What I carry across chats ▸ Knowledge graph",
            code: "knowledge_graph_disabled", status: .refused,
            instruction: "Enable your Knowledge graph in Settings or through setting.set.")
    }

    public static func crossSessionRecallEnabled(dataRoot: URL? = nil) throws -> Bool {
        try policy(dataRoot: dataRoot).cross_session_recall
    }

    public static func adaptivePromotionEnabled(dataRoot: URL? = nil) throws -> Bool {
        try policy(dataRoot: dataRoot).adaptive_promotion
    }

    public static let knowledgeGraphOffMessage =
        "The knowledge graph is off. Enable Settings ▸ What I carry across chats ▸ Knowledge graph to build or read it."
}
