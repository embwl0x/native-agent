import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import NativeAgentCore
import PersistenceCore
import Darwin
import UniformTypeIdentifiers
import CoreFoundation
import SQLite3
// Blueprint: | `AgentContactTaskValues.swift` | Contact task records, worker inputs and results, event parts, reply recovery and job artifacts. |
public enum AgentContactTaskState: String, Codable, Sendable {
    case submitted, working, inputRequired = "input-required", completed, failed, canceled, stopped
    public var terminal: Bool { self == .completed || self == .failed || self == .canceled || self == .stopped }
    var a2aState: String { (self == .stopped ? Self.canceled : self).rawValue }

    static func settled(_ response: ChatResponse) -> (Self, String?) {
        guard let observation = response.terminalState else {
            let reason = "The turn ended without a terminal execution observation. Read its retained run. Do not repeat the work."
            return (.failed, [reason, response.statusDetail].compactMap { $0 }.joined(separator: "\n"))
        }
        let state: Self = switch observation {
        case .completed: .completed
        case .stopped: .canceled
        case .waiting: .inputRequired
        case .interrupted, .failed: .failed
        }
        return (state, response.statusDetail)
    }

    func stopsAfterRestore(lifeID: String?, currentLife: String, hasReplyRecovery: Bool) -> Bool {
        DataRootLife.life(of: lifeID) != currentLife && (!terminal || hasReplyRecovery)
    }
}
public struct AgentContactTask: Codable, Sendable {
    static let maximumReceiptBytes = AgentContactPart.maximumOutputBytes * 2
    static let expiredReplyDetail = "The saved reply has expired. This task's outcome is retained; do not resend automatically."

    public var lifeID: String?
    public let id: String
    public let context: String
    public let owner: String
    public var state: AgentContactTaskState = .submitted
    public var text = ""
    public var parts: [AgentContactPart] = []
    public var detail: String?
    public var failure: ProviderFailure.Report?
    public var updated = Date()
    public var canonicalSession: String?
    public var canonicalRunID: String?
    var awaitingInputCommit: Bool?
    public var bridgeInput: AgentContactBridgeInput?
    public var acceptedOutputModes: [String]?
    public var job: AgentContactJob?
    public var replyTo: String?
    public var toolResult: JSONValue?
    var toolExecutionResultClass: ChatToolOutcome.ExactResultClass?
    public var delegatedCompletions: [String: AgentContactPart]?
    public var approvalIDs: Set<String>?
    public var replyPayloadExpired: Bool?
    public var replyRecovery: AgentContactReplyRecovery?
    public var delegatedCompletionDigests: [String: String]?
    public var callbacks: [String: AgentContactCallback]?
    var owesCallbacks: Bool {
        callbacks?.values.contains { $0.delivered != state.rawValue } == true
    }
    var needsReplyRecovery: Bool {
        !state.terminal || replyRecovery != nil
    }
    mutating func projectRestoredState(currentLife: String) {
        if state.stopsAfterRestore(lifeID: lifeID, currentLife: currentLife, hasReplyRecovery: replyRecovery != nil) {
            state = .stopped
            detail = DataRootLife.stoppedReason
        }
    }
    var hasReplyPayload: Bool {
        !text.isEmpty || !parts.isEmpty || toolResult != nil || failure != nil
            || delegatedCompletions?.isEmpty == false
    }
    var hasExpiredReplyPayload: Bool {
        replyPayloadExpired == true && detail == Self.expiredReplyDetail
    }
    var executionResultClass: ChatToolOutcome.ExactResultClass {
        if let outcome = retainedToolExecution { return outcome }
        switch state {
        case .completed:
            if hasExpiredReplyPayload, canonicalRunID == nil, bridgeInput == nil, replyTo == nil { return .unknown }
            return .succeeded
        case .failed: return .failed
        case .canceled, .stopped: return .cancelled
        default: return .unknown
        }
    }
    var retainedToolExecution: ChatToolOutcome.ExactResultClass? {
        if let toolExecutionResultClass { return toolExecutionResultClass }
        guard state == .completed, canonicalRunID == nil, bridgeInput == nil,
              let fields = toolResult?.objectValue, fields.count == 2, fields["detail"]?.stringValue != nil else { return nil }
        switch fields["status"]?.stringValue {
        case "failed": return .failed
        case "outcome_unknown": return .unknown
        default: return nil
        }
    }
    var steered: Bool {
        state == .completed && toolResult?.objectValue?["status"] == .string("steered")
    }
    func answeringRead(door: String) -> AgentReplyRead? {
        guard steered, let fields = toolResult?.objectValue, let request = fields["requestId"]?.stringValue,
              let context = fields["context"]?.stringValue, BridgeCore.validReplyContext(context), BridgeCore.exactUUID(request) else { return nil }
        let prefix = AgentBridgePrincipal.genericAgentSessionPrefix(owner: owner)
        let session = door.hasPrefix("/") && context.hasPrefix(prefix) ? prefix + context : context
        return AgentReplyRead(door: door, session: session, request: request)
    }
    var answeredHeldSend: String? {
        state == .completed && canonicalRunID == nil ? replyTo : nil
    }
}
public struct AgentContactReplyRecovery: Codable, Sendable {
    public let source: String
    public let detail: String
}
public enum AgentContactEvent: Sendable {
    case snapshot(AgentContactTask)
    case status(AgentContactTask, final: Bool)
    case artifact(task: AgentContactTask, artifactID: String, parts: [AgentContactPart], append: Bool, last: Bool)
}
struct AgentContactTurn: Sendable {
    let taskID: String
    let context: String
    let requestID: String
    let principal: AgentBridgePrincipal
    let parts: [AgentContactPart]
    let attribution: MessageAttribution?
    var footer = ""
    var bindRun: @Sendable (String, String) async throws -> Void = { _, _ in }
    var inputCommitted: @Sendable () async -> Void = {}
    var accepted: EnqueuedUserMessage? = nil
    var bridgeInput: AgentContactBridgeInput? = nil
    var job: AgentContactJob? = nil
    var replyTo: String? = nil
}
enum AgentContactProgress: Sendable {
    case working
    case waiting
    case approval(String)
}
struct AgentContactOutcome: Sendable {
    var state: AgentContactTaskState
    var parts: [AgentContactPart]
    var detail: String? = nil
    var failure: ProviderFailure.Report? = nil
    var replyRecovery: AgentContactReplyRecovery? = nil
    var toolResult: JSONValue? = nil
    var acceptedRunID: String? = nil
}

public struct AgentContactJob: Codable, Sendable, Equatable {
    public let done: String?

    static let skill = "job"
    static let maximumDoneBytes = 2000

    static func folder(taskID: String, dataRoot: URL) -> URL {
        AgentHostConnection.builderWorkspaceRoot(dataRoot: dataRoot).appendingPathComponent("agent-bridge-runs/inbound-jobs/" + taskID)
    }

    static func stage(_ parts: [AgentContactPart], taskID: String, dataRoot: URL) throws -> [String] {
        let input = folder(taskID: taskID, dataRoot: dataRoot).appendingPathComponent("input")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var names: [String] = []
        for case .file(let name, _, let bytes, _) in parts {
            let plain = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
            let saved = "\(names.count + 1)-" + (plain.isEmpty || plain.hasPrefix(".") ? "file" : plain)
            try DurableFiles.writeDataAtomicDurable(bytes, to: input.appendingPathComponent(saved))
            names.append("input/" + saved)
        }
        return names
    }

    static func appendFiles(in folder: URL, taskID: String, to parts: inout [AgentContactPart],
                            budget: inout AgentContactPart.ReplyBudget) throws -> [String] {
        let entries = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let attached = parts.count
        var failures: [String] = []
        for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
            do {
                let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { continue }
                guard let regular = values.isRegularFile else {
                    throw AgentContactFailure(code: -32603, message: "Regular-file metadata is unavailable")
                }
                guard regular else { continue }
                let mime = UTType(filenameExtension: entry.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let attachment = MultimodalAttachment(type: "file", base64: "", mime: mime, name: entry.lastPathComponent, path: entry.path)
                let part = try AgentContactPart.output(attachment, taskID: taskID)
                if !parts.prefix(attached).contains(part) { parts.append(try budget.fitting(part, at: nil)) }
            } catch { failures.append(entry.path + ": " + error.localizedDescription) }
        }
        return failures
    }
}

extension AgentContactTask {
    func replyArtifacts(_ parts: [AgentContactPart]) -> [(id: String, parts: [AgentContactPart])] {
        guard state.terminal else { return [] }
        let parts = state == .completed ? parts : parts.filter { if case .file = $0 { true } else { false } }
        guard !parts.isEmpty else { return [] }
        guard job != nil else { return [(id: id + "-reply", parts: parts)] }
        var artifacts: [(id: String, parts: [AgentContactPart])] = []
        let report = parts.filter { if case .file = $0 { false } else { true } }
        if !report.isEmpty { artifacts.append((id: id + "-reply", parts: report)) }
        let files = parts.filter { if case .file = $0 { true } else { false } }
        for (index, file) in files.enumerated() { artifacts.append((id: id + "-file-\(index + 1)", parts: [file])) }
        return artifacts
    }
}
