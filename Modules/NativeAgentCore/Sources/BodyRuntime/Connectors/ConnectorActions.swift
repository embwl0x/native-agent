import Foundation
import SenseCore
import MacNerves
import Darwin
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ConnectorActions.swift` | Shared connector admission, integer input bounds, Codex handoff reads and receipts |

public struct ConnectorActions: Sendable {
    private let platform: any ConnectorActionPlatform

    public init(platform: any ConnectorActionPlatform) {
        self.platform = platform
    }

    public func runConnectorAction(
        id: String,
        dryRun: Bool,
        input: [String: JSONValue] = [:],
        dataRoot: URL = ApprovalInbox.defaultDataRoot()
    ) async throws -> ConnectorActionReceipt {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let descriptor = connectorActionDescriptors().first(where: { $0.id == trimmed }) else {
            throw NSError(domain: "NativeAgentSwiftOnly", code: -404, userInfo: [
                NSLocalizedDescriptionKey: "That action is gone; grow an ability for it."
            ])
        }

        return try await runConnectorAction(
            descriptor: descriptor,
            dryRun: dryRun,
            input: input,
            dataRoot: dataRoot
        )
    }

    public func runConnectorAction(
        descriptor: ConnectorActionDescriptor,
        dryRun: Bool,
        input: [String: JSONValue] = [:],
        approvedReplayApprovalID: String? = nil,
        dataRoot: URL = ApprovalInbox.defaultDataRoot()
    ) async throws -> ConnectorActionReceipt {
        if !dryRun {
            if let approvalID = approvedReplayApprovalID {
                try await Self.validateApprovedConnectorReplay(
                    approvalID: approvalID,
                    descriptor: descriptor,
                    input: input,
                    dataRoot: dataRoot
                )
            } else if descriptor.requiresApproval {
                throw NSError(domain: "NativeAgentConnectorApproval", code: 403, userInfo: [
                    NSLocalizedDescriptionKey: "Connector action \(descriptor.id) requires an approved replay."
                ])
            }
            let output: JSONValue
            switch descriptor.id {
            case "codex.handoff":
                output = try Self.readCodexHandoff(input: input)
            case "mac_assistant.watch_templates":
                output = try await self.runMacAssistantWatchTemplates()
            case "scheduler.schedule_job", "scheduler.create_job":
                output = try await ScheduledReads.create(input, dataRoot: dataRoot, parts: NativeAgentEngine.forRoot(dataRoot).partBinding)
            case "scheduler.list_jobs":
                output = try await ScheduledReads.list(dataRoot: dataRoot)
            case "scheduler.cancel_job":
                output = try await ScheduledReads.cancel(input["jobId"]?.scalarText ?? "", dataRoot: dataRoot)
            default:
                throw NSError(domain: "NativeAgentSwiftOnly", code: -410, userInfo: [
                    NSLocalizedDescriptionKey: """
                        Connector action \(descriptor.id) needs a live Swift provider executor. This action is registered but no Swift executor owns \
                        its effects yet.
                        """
                ])
            }
            return try await Self.appendConnectorActionReceipt(
                descriptor: descriptor,
                dryRun: false,
                approvalId: approvedReplayApprovalID,
                output: output,
                dataRoot: dataRoot
            )
        }

        let output: JSONValue = .object([
            "actionId": .string(descriptor.id),
            "connectorId": .string(descriptor.connectorId),
            "status": .string("dry_run"),
            "dryRun": .bool(true),
        ])
        return try await Self.appendConnectorActionReceipt(
            descriptor: descriptor,
            dryRun: true,
            approvalId: nil,
            output: output,
            dataRoot: dataRoot
        )
    }

    public func runMacSpotlightSearch(input: [String: JSONValue], toolName: String, turn: Turn) async throws -> JSONValue {
        let query = input["query"]?.scalarText ?? ""
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "NativeAgentSwiftOnly", code: -400, userInfo: [
                NSLocalizedDescriptionKey: "\(toolName) requires query"
            ])
        }
        let result = try await platform.spotlight(input: input, turn: turn)
        return NativeAppSecretRedactor.redactValue(result.toJSON(readContent: nil))
    }

    public func runMacNotify(input: [String: JSONValue], toolName: String, turn: Turn) async throws -> JSONValue {
        let note = try NotificationDefaults.parseInput(input, toolName: toolName)
        var obj = await platform.postMessage(note, turn: turn)
        obj.merge(AppToolExecutor.notificationEcho(note)) { _, new in new }
        return .object(obj)
    }

    public func runMacAssistantWatchTemplates() async throws -> JSONValue {
        let impl = platform.macAssistantStatusClient()
        let status = try await impl.macAssistantStatus(lightweight: false)
        return status.toJSON()
    }

    public static func readCodexHandoff(input: [String: JSONValue]) throws -> JSONValue {
        let includeText = ConnectorInputValue.bool(input["includeText"], default: false)
        let maxChars = try Self.connectorInputInt(input["maxChars"], default: 8_000, min: 500, max: 50_000)
        let maxEntries = try Self.connectorInputInt(input["maxEntries"], default: 5, min: 1, max: 25)
        let maxEntryChars = try Self.connectorInputInt(input["maxEntryChars"], default: 2_000, min: 500, max: 10_000)
        let path = CodexHandoff.path
        var entry = stat()
        let exists = stat(path.path, &entry) == 0
        if !exists, errno != ENOENT {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path.path])
        }
        let rawText = exists ? try String(contentsOf: path, encoding: .utf8) : ""
        let redacted = NativeAppSecretRedactor.redactText(rawText)
        let entries = Self.recentMarkdownEntries(redacted, maxEntries: maxEntries, maxEntryChars: maxEntryChars)
        var obj: [String: JSONValue] = [
            "status": .string(exists ? "available" : "missing"),
            "path": .string(path.path),
            "exists": .bool(exists),
            "updatedAt": exists ? .string(ManifestSigner.isoTimestamp(Date(
                timeIntervalSince1970: Double(entry.st_mtimespec.tv_sec) + Double(entry.st_mtimespec.tv_nsec) / 1_000_000_000))) : .null,
            "entryCount": .int(Int64(entries.count)),
            "entries": .array(entries.map { .string($0) }),
        ]
        if includeText {
            obj["text"] = .string(String(redacted.prefix(maxChars)))
        }
        return .object(obj)
    }

    public static func recentMarkdownEntries(_ text: String, maxEntries: Int, maxEntryChars: Int) -> [String] {
        let chunks = text
            .components(separatedBy: "\n## ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return chunks.suffix(maxEntries).map { chunk in
            let restored = chunk.hasPrefix("#") ? chunk : "## \(chunk)"
            return String(restored.prefix(maxEntryChars))
        }
    }

    public static func connectorInputInt(
        _ raw: JSONValue?, default defaultValue: Int, min: Int = Int.min, max: Int = Int.max
    ) throws -> Int {
        guard let raw else { return Swift.max(min, Swift.min(max, defaultValue)) }
        let value: Int?
        switch raw {
        case .int(let integer):
            value = Int(exactly: integer)
        case .double(let number):
            value = Int(exactly: number)
        case .string(let text):
            value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            value = nil
        }
        guard let value else {
            throw NSError(domain: "NativeAgentInput", code: -400, userInfo: [NSLocalizedDescriptionKey: """
                A supplied numeric limit, offset or duration is not an integer. Correct the argument; defaults apply only when omitted.
                """])
        }
        return Swift.max(min, Swift.min(max, value))
    }

    public static func validateApprovedConnectorReplay(
        approvalID: String,
        descriptor: ConnectorActionDescriptor,
        input: [String: JSONValue],
        dataRoot: URL
    ) async throws {
        let record = try await ApprovalInbox(root: dataRoot).get(approvalID)
        guard record.status == "resolved", record.decision == "approved",
              let replay = ApprovalExecution.connectorActionApprovalReplay(from: record),
              replay.actionID == descriptor.id,
              replay.connectorID == descriptor.connectorId,
              replay.input == input else {
            throw NSError(domain: "NativeAgentConnectorApproval", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "Connector execution no longer matches the exact approved payload."
            ])
        }
    }

    public static func appendConnectorActionReceipt(
        descriptor: ConnectorActionDescriptor,
        dryRun: Bool,
        approvalId: String?,
        output: JSONValue,
        dataRoot: URL = ApprovalInbox.defaultDataRoot()
    ) async throws -> ConnectorActionReceipt {
        let reply = ToolResult(output)
        let directRead = !dryRun && ["codex.handoff", "mac_assistant.watch_templates"].contains(descriptor.id)
        let facts = (directRead ? ChatToolOutcome.ExactResultClass.succeeded : reply.outcome).receipt
        let status = facts.ok == false ? facts.status : directRead ? "completed" : output.objectValue?["status"]?.stringValue ?? (
            facts.ok == true ? "completed" : facts.status)
        let createdAt = ManifestSigner.isoTimestamp(Date())
        return try await settle {
            do {
                return try await ConnectorActionReceipt.append(
                    actionId: descriptor.id, connectorId: descriptor.connectorId,
                    name: descriptor.name, status: status, ok: facts.ok, dryRun: dryRun,
                    approvalId: approvalId, createdAt: createdAt,
                    output: reply.payload, dataRoot: dataRoot
                )
            } catch {
                throw NSError(domain: "NativeAgentConnectorSettlement", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Connector action returned \(status), but its receipt could not be saved: \(error.localizedDescription)",
                    NSUnderlyingErrorKey: error,
                    "actionId": descriptor.id,
                    "returnedStatus": status,
                    "returnedOutput": NativeAppSecretRedactor.redactValue(output),
                ])
            }
        }
    }
}
