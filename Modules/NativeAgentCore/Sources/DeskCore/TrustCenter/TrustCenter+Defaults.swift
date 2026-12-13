import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TrustCenter+Defaults.swift` | Canonical scalar defaults shared with typed and phone reads. |

extension TrustCenter {
    private static let defaultRequireBackupBeforeWrite = true
    private static let defaultInboxEnabled = true

    package nonisolated static func requiresBackupBeforeWrite(_ policy: TrustPolicy) -> Bool {
        policy.filePolicy?.requireBackupBeforeWrite ?? defaultRequireBackupBeforeWrite
    }

    package nonisolated static func inboxEnabled(in policy: [String: JSONValue]) -> Bool {
        if case .bool(let enabled)? = policy["inboxPolicy"]?.objectValue?["enabled"] { return enabled }
        return defaultInboxEnabled
    }

    nonisolated func loadTypedPolicyChecked() throws -> TrustPolicy {
        try TrustPolicy(policyObject: loadAuthorizationSnapshotChecked().policy)
    }

    package nonisolated func loadMultimodalPolicyChecked() throws -> TrustMultimodalPolicy {
        guard let multimodal = try loadTypedPolicyChecked().multimodalPolicy else {
            throw Self.policyUnavailable("the effective policy is missing the multimodal block")
        }
        return multimodal
    }

    public nonisolated func defaultTrustPolicy() -> [String: JSONValue] {
        var policy: [String: JSONValue] = [:]
        policy["permissionLevel"] = .string("balanced")
        policy["autonomyDefault"] = .string("supervised")
        policy["appDataRoot"] = .string(dataRoot.path)
        policy["filePolicy"] = .object([
            "workspaceRoots": .array(TrustCenterDefaultWorkspaceRoots.defaultRootPaths(dataRoot: dataRoot).map { .string($0) }),
            "requireBackupBeforeWrite": .bool(Self.defaultRequireBackupBeforeWrite),
            "outsideWorkspaceDefault": .string("deny"),
        ])
        policy["chromeControlPolicy"] = .object([
            "enabled": .bool(false),
        ])
        let multimodal = TrustMultimodalPolicy()
        policy["multimodalPolicy"] = .object([
            "screen_capture": .bool(multimodal.screen_capture),
            "vision_api_calls": .bool(multimodal.vision_api_calls),
            "file_ingestion_pdf": .bool(multimodal.file_ingestion_pdf),
            "file_ingestion_docx": .bool(multimodal.file_ingestion_docx),
            "image_generation_openai": .bool(multimodal.image_generation_openai),
            "tts_openai": .bool(multimodal.tts_openai),
        ])
        policy["trainingPolicy"] = .object([
            "dream_scheduler": .bool(true),
            "rem_cycle_enabled": .bool(true),
        ])
        policy["personalityPolicy"] = .object([
            "dream_cycle_enabled": .bool(true),
        ])
        policy["memoryPolicy"] = .object([
            "cross_session_recall": .bool(true),
            "knowledge_graph_enabled": .bool(true),
            "adaptive_promotion": .bool(TrustMemoryPolicy.adaptivePromotionDefault),
            "vault_enabled": .bool(true),
            "vault_require_encryption": .bool(true),
        ])
        policy["inboxPolicy"] = .object(["enabled": .bool(Self.defaultInboxEnabled)])
        policy["macControlPolicy"] = .object(Self.defaultMacControlPolicy)
        policy["securityPolicy"] = .object([
            "signedRemoteCommandsRequired": .bool(true),
            "auditReceiptsEnabled": .bool(true),
            "allowAppNotifications": .bool(true),
            "killSwitchEnabled": .bool(false),
        ])
        return policy
    }

    nonisolated static var defaultMacControlPolicy: [String: JSONValue] {
        MacControlPolicyWireSnapshot().wireValue.mapValues { JSONValue(fromFoundation: $0) }
    }
}
