import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import CoreGraphics
import AppKit
import ApplicationServices
import UserNotifications

// Blueprint: | `MacControlContracts.swift` | `MacControlResult`, `MacControlClient`, `MacMotorCount`: Dispatch receipts and policy categories |

public struct MacControlResult: Sendable, Equatable {
    public let ok: Bool
    public let action: String
    public private(set) var output: JSONValue
    public let error: String?
    public let durationMs: Int
    public let httpStatus: Int?
    public let operationId: String?
    public let operationState: MacControlOperationState?
    public let verification: MotorVerificationState?
    public let nativePage: NativePage?
    var pendingExecutionKey: MacControlOperationStore.ExecutionKey?

    public init(
        ok: Bool,
        action: String,
        output: JSONValue,
        error: String?,
        durationMs: Int,
        httpStatus: Int? = nil,
        operationId: String? = nil,
        operationState: MacControlOperationState? = nil,
        verification: MotorVerificationState? = nil,
        nativePage: NativePage? = nil
    ) {
        self.ok = ok
        self.action = action
        self.output = output
        self.error = error
        self.durationMs = durationMs
        self.httpStatus = httpStatus
        self.operationId = operationId
        self.operationState = operationState
        self.verification = verification ?? output.objectValue?["verification"]?.stringValue.flatMap(MotorVerificationState.init(rawValue:))
        self.nativePage = nativePage
    }

    private var receiptStatus: JSONValue {
        let fields = output.objectValue
        return fields?["status"] ?? .string(!ok ? "failed" : fields?["partial"] == .bool(true) ? "partial" : "completed")
    }

    var completion: MacControlReceiptCompletion? {
        guard ok, httpStatus != 202 else { return nil }
        return receiptStatus.stringValue.flatMap(MacControlReceiptCompletion.init(rawValue:))
    }

    func recording(_ observations: [String: JSONValue]) -> Self {
        guard !observations.isEmpty, case .object(let fields) = output else { return self }
        var result = self
        result.output = .object(fields.merging(observations) { _, new in new })
        return result
    }

    package func told(readContent: OwnedProgramRunner.ReadContent?, text: String? = nil, screenAfter: JSONValue? = nil, came: ActCame? = nil) -> JSONValue {
        var fields = output.objectValue ?? ["output": output]
        fields["status"] = receiptStatus
        fields["ok"] = .bool(ok)
        fields["operation_state"] = operationState.map { .string($0.rawValue) }
        fields["verification"] = verification.map { .string($0.rawValue) }
        fields["http_status"] = httpStatus.map { .int(Int64($0)) }
        if let error { fields["error"] = .string(error) }
        if let text { fields["text"] = .string(text) }
        if let came { fields[ActCame.key] = came.json }
        fields["screen_after"] = screenAfter
        if fields["remedy"] == .null { fields["remedy"] = nil }
        let content = JSONValue.object(fields)
        fields["operation_id"] = operationId.map(JSONValue.string)
        let result = JSONValue.object(fields)
        readContent?.record(result, content: content)
        return result
    }

    public func toJSON(readContent: OwnedProgramRunner.ReadContent?, text: String? = nil, screenAfter: JSONValue? = nil, came: ActCame? = nil) -> JSONValue {
        let outputFields = output.objectValue ?? [:]
        var fields: [String: JSONValue] = [
            "status": receiptStatus,
            "partial": .bool(outputFields["partial"] == .bool(true)),
            "ok": .bool(ok),
            "action": .string(action),
            "output": output,
            "durationMs": .int(Int64(durationMs)),
            "httpStatus": httpStatus.map { .int(Int64($0)) } ?? .null,
            "operationId": operationId.map { .string($0) } ?? .null,
            "operationState": operationState.map { .string($0.rawValue) } ?? .null,
            "verification": verification.map { .string($0.rawValue) } ?? .null,
        ]
        fields["error"] = error.map(JSONValue.string)
        fields["text"] = text.map(JSONValue.string)
        fields[ActCame.key] = came?.json
        fields["screen_after"] = screenAfter
        for key in ["delivery", "effects", "recorded", "delivered", "posted", "deferredUntil", "message", "notificationId"] {
            fields[key] = outputFields[key]
        }
        if !ok, case .object(let output) = output, let remedy = output["remedy"] { fields["remedy"] = remedy }
        let result = JSONValue.object(fields)
        readContent?.record(result,
            content: .object(fields.filter { !["durationMs", "operationId"].contains($0.key) }))
        return result
    }
}

public struct MacControlCancellationResult: Sendable, Equatable {
    public let operationId: String
    public let state: MacControlOperationState
    public let acknowledged: Bool

    public init(operationId: String, state: MacControlOperationState, acknowledged: Bool) {
        self.operationId = operationId
        self.state = state
        self.acknowledged = acknowledged
    }
}


public enum MacControlError: Error, Sendable, Equatable, LocalizedError {
    case unknownAction(String)
    case missingField(String)
    case sensitivePathDenied(String)
    case appControlFailed(String)
    case applescriptFailed(String)
    case notificationFailed(String)
    case malformedResponse(String)
    case ioFailure(String)
    case operation(String)

    public var errorDescription: String? {
        switch self {
        case .unknownAction(let a): return "unknown_mac_action: \(a). Choose a supported action from app {find:\"Mac\"}."
        case .missingField(let f): return "missing_field: \(f). Supply this field in the action's args; use app {find:\"Mac\"} for its accepted shape."
        case .sensitivePathDenied(let p): return """
            sensitive_path_denied: \(p). Choose a path outside protected app data in the action's path argument; this boundary cannot be bypassed.
            """
        case .appControlFailed(let s): return "app_control_failed: \(s). Inspect the affected app with mac.look before another action."
        case .applescriptFailed(let s): return """
            applescript_failed: \(s). Correct the reported script or per-app Automation grant before execution; inspect the affected app with mac.look for \
            possible effects.
            """
        case .notificationFailed(let s): return """
            notification_failed: \(s). Inspect NativeAgent's notification settings in System Settings > Notifications > NativeAgent before deciding whether \
            another send is appropriate.
            """
        case .malformedResponse(let s):
            return "malformed_mac_response: \(s). Inspect the affected app with mac.look; repair the response producer before another action."
        case .ioFailure(let s):
            return "mac_io_failed: \(s). Inspect the named path with files.info and correct the reported file-access cause before another write."
        case .operation(let s): return """
            mac_operation_failed: \(s). Inspect the affected app with mac.look before another action; preserve mac_control/operations.json while repairing \
            the reported operation-store cause.
            """
        }
    }
}


public protocol MacControlClient: MotorActionReadModelProviding, Sendable {
    func dispatch(action: String, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult
    func cancel(operationId: String) async throws -> MacControlCancellationResult

    func dispatchApprovedInjection(
        action: String,
        body: [String: JSONValue],
        capability: MacInjectionCapability,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult
}

public final class MacMotorCount: MacControlClient {
    private let host: any MacControlClient
    private let count = Mutex(0)
    public init(_ host: any MacControlClient) { self.host = host }
    public var started: Int { count.withLock { $0 } }

    @concurrent public func dispatch(action: String, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        try await counted(action) { try await self.host.dispatch(action: action, body: body, turn: turn, context: context) }
    }

    @concurrent public func dispatchApprovedInjection(
        action: String, body: [String: JSONValue], capability: MacInjectionCapability,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        try await counted(action) { try await self.host.dispatchApprovedInjection(action: action, body: body, capability: capability, turn: turn,
            context: context) }
    }

    public func cancel(operationId: String) async throws -> MacControlCancellationResult {
        try await host.cancel(operationId: operationId)
    }

    public func motorActionReadModel(actionId: String) async throws -> MotorActionReadModel? {
        try await host.motorActionReadModel(actionId: actionId)
    }

    private func counted(_ action: String, _ run: () async throws -> MacControlResult) async throws -> MacControlResult {
        let name = action.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !macControlLiveReadActions.contains(name) else { return try await run() }
        do {
            let result = try await run()
            if result.operationState != .refused, result.operationState != .blocked { count.withLock { $0 += 1 } }
            return result
        } catch let error as ToolFailureError where error.effects == .none {
            throw error
        } catch {
            count.withLock { $0 += 1 }
            throw error
        }
    }
}


public let macControlDispatchableActions: Set<String> = Set([
    "notify",
    "applescript",
    "volume",
    "file/read",
    "file/write",
    "file/list",
    "file/move",
    "file/trash",
    "focus_app",
    "quit_app",
    "spotlight",
    "shell",
    "keystroke",
    "click",
])
    .union(macControlAccessibilityReadActions)
    .union(macControlAccessibilityActActions)
    .union(macControlAppNavigationActions)
    .union(macControlClipboardActions)
    .union(macControlDocumentReadActions)

public let macControlLiveReadActions: Set<String> = macControlAccessibilityReadActions.union(macControlClipboardReadActions)
    .union(macControlDocumentReadActions).union(["file/read", "file/list", "spotlight"])

public let macControlAccessibilityReadActions: Set<String> = [
    "view",
    "look",
    "attention",
    "menu",
]

public let macControlAccessibilityActActions: Set<String> = [
    "ax_act",
    "act",
    "hand",
    "menu_press",
]

public let macControlAppNavigationActions: Set<String> = [
    "open_target",
]

public let macControlAccessibilityInjectionActions: Set<String> =
    macControlAccessibilityActActions.union(["keystroke", "click"])

public let macControlTakeoverActions: Set<String> = macControlAccessibilityInjectionActions
    .union(macControlClipboardWriteActions)
    .union(["focus_app", "quit_app", "open_target", "applescript"])

public let macControlClipboardReadActions: Set<String> = [
    "clipboard_read",
]

public let macControlClipboardWriteActions: Set<String> = [
    "clipboard_write",
]

public let macControlClipboardActions: Set<String> =
    macControlClipboardReadActions.union(macControlClipboardWriteActions)

public let macControlDocumentReadActions: Set<String> = [
    "read",
]

public func macControlGateCategory(forAction action: String) -> String? {
    if macControlAccessibilityReadActions.contains(action)
        || macControlAccessibilityInjectionActions.contains(action)
        || macControlAppNavigationActions.contains(action)
        || macControlClipboardActions.contains(action)
        || macControlDocumentReadActions.contains(action) { return MacControlCategory.accessibility.rawValue }
    switch action {
    case "applescript":                                   return MacControlCategory.applescript.rawValue
    case "focus_app", "quit_app":                          return MacControlCategory.accessibility.rawValue
    case "system", "volume":                              return MacControlCategory.system.rawValue
    case "file/read", "file/write", "file/list",
         "file/move", "file/trash":                       return MacControlCategory.fileOps.rawValue
    case "notify":                                        return MacControlCategory.notifications.rawValue
    case "shell":                                         return MacControlCategory.shell.rawValue
    case "spotlight":                                     return MacControlCategory.spotlight.rawValue
    default:                                              return nil
    }
}

public func macControlFilePolicyPathKeys(forAction action: String) -> [String] {
    switch action {
    case "file/read", "file/write", "file/list", "file/trash": return ["path"]
    case "file/move": return ["src", "dst"]
    case "read": return ["path"]
    default: return []
    }
}


public protocol MacControlPolicyProvider: Sendable {
    func currentPolicy(turn: Turn) async throws -> MacControlPolicy
    func authorize(tool: String, input: [String: JSONValue], turn: Turn) async -> (level: PermissionLaw.Verdict, reason: String, remedy: JSONValue?)?
}
