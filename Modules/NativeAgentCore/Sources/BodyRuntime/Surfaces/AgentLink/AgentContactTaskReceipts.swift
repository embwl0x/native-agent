import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `AgentContactTaskReceipts.swift` | A contact's message and the task it became, two rows of `Asked` written at once, so one message has one task; a task's reply goes when its time is over and its outcome stays |

extension AgentContactTasks {
    private struct Claim: Codable {
        var lifeID: String?
        var taskID: String?
    }

    private struct EarlierClaim: Decodable {
        let lifeID: String?
        let key: String
        let digest: String
        let receipt: String?
        let at: Date
    }

    var asked: Asked { Asked.at(dataRoot) }

    static func messageKey(principal: String, protocolName: String, messageID: String) -> String {
        SHA256Hex.of(utf8: "\(principal)\u{1F}\(protocolName)\u{1F}\(messageID)")
    }

    func taskTaken(by key: String, digest: String) throws -> String? {
        guard let saved = try asked.row(.message, key) else { return nil }
        guard saved.digest == digest else {
            throw AgentContactFailure(code: -32602, message: "That message ID was already used for different content. Read its retained task; do not resend.")
        }
        let claim: Claim = try Asked.value(saved.facts)
        if let id = claim.taskID { return id }
        throw try DataRootLife.isCurrent(claim.lifeID, in: dataRoot) ? Self.beingAccepted
            : AgentContactFailure(code: -32004, message: "That message is stopped (restored). Start a new task in the conversation.")
    }

    static var beingAccepted: AgentContactFailure { .init(code: -32004, message: "That message is already being accepted") }

    func makeRoom() throws {
        guard records.count >= capacity else { return }
        guard let oldest = order.first(where: { id in
            guard let record = records[id], !record.task.needsReplyRecovery, record.worker == nil,
                  record.waiters.isEmpty, record.subscribers.isEmpty else { return false }
            return !pushDeliveries.keys.contains { $0.hasPrefix(id + ":") }
        }) else { throw AgentContactFailure(code: -32004, message: "Too much work is active. Try again later.") }
        records.removeValue(forKey: oldest)
        order.removeAll { $0 == oldest }
        pushConfigs.removeValue(forKey: oldest)
    }

    func admit(_ created: AgentContactTask, for key: String, digest: String, push: AgentContactPushConfig? = nil,
               rawTool: Bool = false) throws -> AgentContactTask {
        var task = created
        task.lifeID = try DataRootLife.current(in: dataRoot)
        guard records[task.id] == nil, try retainedTask(id: task.id, owner: task.owner) == nil else {
            throw AgentContactFailure(code: -32602, message: "This request already has retained task evidence. Read its result; do not resend.")
        }
        try makeRoom()
        try Task.checkCancellation()
        if let push {
            try push.keep()
            task.callbacks = [push.id: push.callback]
        }
        let claim = Asked.Kept(key: key, digest: digest, state: "answered", at: Date(),
                               facts: try Asked.text(Claim(lifeID: task.lifeID, taskID: task.id)))
        guard try asked.claim(.message, claim, with: (.task, task.kept())) else { throw Self.beingAccepted }
        order.append(task.id)
        records[task.id] = Record(task: task, rawTool: rawTool)
        if let push { pushConfigs[task.id] = [push.id: push] }
        return task
    }

    func retain(_ task: AgentContactTask) throws { try asked.save(.task, task.kept()) }

    func retainedTask(id: String, owner: String) throws -> AgentContactTask? {
        try retainedTask(key: AgentContactTask.key(id: id, owner: owner), in: nil)
    }

    func retainedTask(key: String, in page: [String: Asked.Kept]?) throws -> AgentContactTask? {
        do { return try asked.row(.task, key, in: page).map { try AgentContactTask($0, in: asked) } }
        catch let lost as Asked.Unreadable {
            throw AgentContactFailure(code: -32603, message: "The retained task at key \(lost.key) is invalid. Existing bytes were preserved.")
        }
    }

    func retainedTasks(owner: String) throws -> [AgentContactTask] {
        try asked.rows([.task], where: "json_extract(facts, '$.owner') = ?", [owner], answers: false).map { try AgentContactTask($0.row, in: asked) }
    }

    func unsettledTasks() throws -> [String: String] {
        Dictionary(try retainedTasksAwaitingRecovery().filter { !$0.state.terminal }.map { ($0.id, $0.owner) }, uniquingKeysWith: { first, _ in first })
    }

    func retainedTasksAwaitingRecovery() throws -> [AgentContactTask] {
        let life = try DataRootLife.current(in: dataRoot)
        return try asked.rows([.task], where: "open").map { try AgentContactTask($0.row, in: asked) }.filter { DataRootLife.life(of: $0.lifeID) == life }
    }

    static func earlierClaim(_ name: String, _ bytes: Data) throws -> Asked.Kept {
        let claim = try JSONDecoder().decode(EarlierClaim.self, from: bytes)
        guard SHA256Hex.of(utf8: claim.key) == name else { throw CocoaError(.fileReadCorruptFile) }
        let task = try claim.receipt.map { receipt -> String in
            guard let id = try JSONValue.parse(Data(receipt.utf8)).objectValue?["taskID"]?.stringValue else { throw CocoaError(.fileReadCorruptFile) }
            return id
        }
        return Asked.Kept(key: name, digest: claim.digest, state: task == nil ? "claimed" : "answered", at: claim.at,
                          facts: try Asked.text(Claim(lifeID: claim.lifeID, taskID: task)))
    }

    static func earlierTask(_ key: String, _ receipt: Data) throws -> Asked.Kept {
        let task = try JSONDecoder().decode(AgentContactTask.self, from: receipt)
        guard NativeAgentA2AWire.locator(task.id) != nil, AgentContactTask.key(id: task.id, owner: task.owner) == key else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try task.kept()
    }

    static func completionDigest(_ part: AgentContactPart) throws -> String {
        try StableHash.sortedJSONSHA256(part)
    }
}

extension AgentContactTask {
    private struct Reply: Codable {
        let text: String
        let parts: [AgentContactPart]
        let toolResult: JSONValue?
        let delegatedCompletions: [String: AgentContactPart]?
        let failure: ProviderFailure.Report?
    }

    static func key(id: String, owner: String) -> String { SHA256Hex.of(utf8: owner + "\u{1f}" + id) }

    init(_ row: Asked.Kept, in asked: Asked) throws {
        self = try Asked.value(row.facts)
        guard let answer = row.answer else { return }
        guard !answer.isEmpty else {
            replyPayloadExpired = true
            detail = Self.expiredReplyDetail
            return
        }
        let reply: Reply = try Asked.value(answer)
        text = reply.text
        parts = reply.parts
        toolResult = try resolvingSteer(reply.toolResult, in: asked)
        delegatedCompletions = reply.delegatedCompletions
        failure = reply.failure
        for id in (delegatedCompletions ?? [:]).keys { delegatedCompletionDigests?[id] = nil }
    }

    func resolvingSteer(_ result: JSONValue?, in asked: Asked) throws -> JSONValue? {
        guard case .object(var fields)? = result, fields["status"] == .string("steered"), fields["context"]?.stringValue == nil,
              let request = fields["requestId"]?.stringValue, let run = fields["runId"]?.stringValue, let session = canonicalSession else {
            return result
        }
        let matches = try asked.rows([.task], where: """
            CASE WHEN json_valid(facts) THEN json_extract(facts, '$.owner') = ? AND json_extract(facts, '$.canonicalSession') = ?
            AND json_extract(facts, '$.canonicalRunID') = ? END
            """, [owner, session, run], answers: false)
        guard matches.count == 1 else { return result }
        let reader: AgentContactTask = try Asked.value(matches[0].row.facts)
        guard matches[0].row.key == Self.key(id: reader.id, owner: owner), reader.id == "na3.\(reader.context).\(request)" else { return result }
        fields["context"] = .string(reader.context)
        return .object(fields)
    }

    func kept() throws -> Asked.Kept {
        var facts = self
        facts.text = ""; facts.parts = []; facts.toolResult = nil; facts.delegatedCompletions = nil; facts.failure = nil
        facts.toolExecutionResultClass = retainedToolExecution
        if let delegatedCompletions {
            facts.delegatedCompletionDigests = (delegatedCompletionDigests ?? [:])
                .merging(try delegatedCompletions.mapValues { try AgentContactTasks.completionDigest($0) }) { _, new in new }
        }
        let answer = hasReplyPayload ? try Asked.text(Reply(text: text, parts: parts, toolResult: toolResult,
                                                            delegatedCompletions: delegatedCompletions, failure: failure)) : nil
        let row = Asked.Kept(key: Self.key(id: id, owner: owner), state: state.rawValue, at: updated, open: !state.terminal || owesCallbacks,
                             ages: state.terminal && replyRecovery == nil && !owesCallbacks, facts: try Asked.text(facts), answer: answer)
        guard row.facts.utf8.count + (answer?.utf8.count ?? 0) <= Self.maximumReceiptBytes else {
            throw AgentContactFailure(code: -32602, message: "The retained reply reached its size limit")
        }
        return row
    }
}
