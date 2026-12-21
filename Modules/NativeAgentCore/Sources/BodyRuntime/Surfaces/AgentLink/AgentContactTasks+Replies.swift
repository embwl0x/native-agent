import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import NativeAgentCore
import PersistenceCore
import Darwin
import CoreFoundation
import CryptoKit
// Blueprint: | `AgentContactTasks+Replies.swift` | Retained caller results, canonical task reply recovery and exact fetch accounting. |

extension AgentContactTasks {
    private static let restartedBeforeReply = "The app restarted before the turn finished. Do not resend automatically."

    public func callerResultTarget(_ route: AgentBridgeCompletionRoute) throws -> AgentContactTask {
        guard route.surface == "caller-result", let owner = route.destinationId,
              let context = route.threadId, let request = route.correlationId else { throw AgentContactFailure.missing }
        let task = try get("na3.\(context).\(request)", owner: owner)
        guard task.context == context, task.canonicalSession == route.sessionId else { throw AgentContactFailure.missing }
        return task
    }
    public func appendCallerResult(_ part: AgentContactPart, artifactID: String,
                                   route: AgentBridgeCompletionRoute) throws -> Bool {
        try Task.checkCancellation()
        var task = try callerResultTarget(route)
        guard let accepted = part.accepted(in: task.acceptedOutputModes ?? ["*/*"]) else {
            throw AgentContactFailure(code: -32602, message: "The caller cannot accept this completion")
        }
        if let digest = task.delegatedCompletionDigests?[artifactID] {
            guard digest == (try Self.completionDigest(accepted)) else {
                throw AgentContactFailure(code: -32602, message: "Completion identity conflicts with retained content")
            }
            return false
        }
        var completions = task.delegatedCompletions ?? [:]
        if let retained = completions[artifactID] {
            guard retained == accepted else { throw AgentContactFailure(code: -32602, message: "Completion identity conflicts with retained content") }
            return false
        }
        guard completions.count + (task.delegatedCompletionDigests?.count ?? 0) < 64 else {
            throw AgentContactFailure(code: -32602, message: "The caller cannot accept this completion")
        }
        completions[artifactID] = accepted
        task.delegatedCompletions = completions
        task.updated = Date()
        guard try JSONEncoder().encode(task).count <= AgentContactTask.maximumReceiptBytes else {
            throw AgentContactFailure(code: -32602, message: "The retained reply reached its size limit")
        }
        try retainCompletionReplies(task)
        try retain(task)
        records[task.id]?.task = task
        broadcast(task.id, .artifact(task: task, artifactID: artifactID, parts: [accepted], append: false, last: true))
        return true
    }
    public func get(_ id: String, owner: String) throws -> AgentContactTask {
        if let record = records[id] {
            guard record.task.owner == owner else { throw AgentContactFailure.missing }
            if record.task.needsReplyRecovery, record.worker == nil, record.task.approvalIDs?.isEmpty != false,
               let recovered = try canonicalReply(record.task) {
                records[id]?.task.approvalIDs = recovered.approvals
                finish(id, outcome: recovered.outcome)
            }
            guard let task = records[id]?.task else { throw AgentContactFailure.missing }
            try retainCompletionReplies(task)
            restoreCallbacks(task)
            return recoverRestartedReply(records[id]?.task ?? task)
        }
        guard NativeAgentA2AWire.locator(id) != nil else { throw AgentContactFailure.missing }
        guard var task = try retainedTasks(id: id, owner: owner).first else { throw AgentContactFailure.missing }
        try task.projectRestoredState(currentLife: DataRootLife.current(in: dataRoot))
        if task.needsReplyRecovery {
            if restoredInput[id] != nil { task.awaitingInputCommit = nil }
            var checkpointed = false
            if let session = task.canonicalSession, let run = task.canonicalRunID {
                checkpointed = try TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run)
            }
            var queued: AgentContactTurn?
            if let send = task.replyTo, HeldSends(dataRoot: dataRoot).read(send).answered?.by == task.id {
                task.state = .completed
                task.text = HeldSends.answeredNote(send)
                task.parts = [.text(task.text)]
                task.detail = nil
            } else if let recovered = try canonicalReply(task) {
                if !task.state.terminal { task.state = recovered.outcome.state }
                task.approvalIDs = recovered.approvals
                task.parts = recovered.outcome.parts.compactMap { $0.accepted(in: task.acceptedOutputModes ?? ["*/*"]) }
                task.text = task.parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
                task.detail = recovered.outcome.detail
                task.replyRecovery = recovered.outcome.replyRecovery
                if let result = recovered.outcome.toolResult { task.toolResult = result }
            } else if task.state.terminal {
            } else if let approvals = task.approvalIDs, !approvals.isEmpty {
                task.state = .inputRequired
                task.detail = "Waiting for the user to answer the permission card"
            } else if checkpointed {
                task.state = .working
                task.detail = "The interrupted turn is awaiting recovery"
                if let session = task.canonicalSession, let run = task.canonicalRunID,
                   (try? TurnRunner.hasResumableReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run)) == true {
                    resuming.insert(id)
                }
            } else if let turn = restoredInput.removeValue(forKey: id) {
                queued = turn
                task.state = .working
                task.detail = "Queued in the conversation behind the turn ahead of it"
                resuming.insert(id)
            } else if !launchRecovered, task.canonicalRunID != nil {
                task.state = .working
                task.detail = Self.recovering
            } else {
                task.state = .failed
                task.detail = Self.restartedBeforeReply
            }
            task.updated = Date()
            try retain(task)
            if !task.state.terminal || task.replyRecovery != nil {
                guard records.count < capacity else { throw AgentContactFailure(code: -32004, message: "Too much work is active. Try again later.") }
                records[id] = Record(task: task)
                order.append(id)
                scheduleApprovalRefresh()
                if let queued {
                    let runner = self.runner
                    startWorker(id) { try await runner(queued) { progress in await self.progress(id, progress) } }
                }
            }
        } else {
            task = recoverRestartedReply(task)
        }
        try retainCompletionReplies(task)
        restoreCallbacks(task)
        return task
    }
    private func recoverRestartedReply(_ original: AgentContactTask) -> AgentContactTask {
        guard original.state == .failed, original.detail == Self.restartedBeforeReply, original.text.isEmpty,
              original.parts.isEmpty, original.replyRecovery == nil,
              let session = original.canonicalSession, original.canonicalRunID != nil else { return original }
        var task = original
        do {
            guard try DataRootLife.isCurrent(task.lifeID, in: dataRoot), let recovered = try canonicalReply(task) else { return task }
            task.parts = recovered.outcome.parts.compactMap { $0.accepted(in: task.acceptedOutputModes ?? ["*/*"]) }
            task.text = task.parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
            task.replyRecovery = recovered.outcome.replyRecovery
            guard !task.parts.isEmpty || task.replyRecovery != nil else { return task }
            task.updated = Date()
            try retain(task)
            records[task.id]?.task = task
        } catch {
            let cause = (error as? AgentContactFailure)?.message ?? error.localizedDescription
            task.replyRecovery = AgentContactReplyRecovery(source: "chat/messages/\(session).jsonl",
                detail: "The saved reply could not be recovered. \(cause) Do not resend the work.")
        }
        return task
    }
    private func retainCompletionReplies(_ task: AgentContactTask) throws {
        for (artifactID, part) in task.delegatedCompletions ?? [:] {
            guard case .text(let text) = part else { continue }
            var completion = AgentContactTask(id: "na3.\(task.context).\(artifactID)", context: task.context, owner: task.owner)
            completion.lifeID = task.lifeID
            guard try retainedTasks(id: completion.id, owner: completion.owner).isEmpty else { continue }
            completion.state = .completed
            completion.text = text
            completion.parts = [part]
            completion.canonicalSession = task.canonicalSession
            completion.updated = task.updated
            try retain(completion)
        }
    }
    func recordReplyFetch(_ task: AgentContactTask, prose: String?, offset: Int = 0, byteOffset: Int? = nil, files: Bool) {
        AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: task.owner, outbound: true)
        guard let session = task.canonicalSession, let run = task.canonicalRunID else { return }
        let current = records[task.id]?.task ?? task
        guard current.owner == task.owner, current.canonicalSession == session, current.canonicalRunID == run,
              !current.hasExpiredReplyPayload else { return }
        if current.text.isEmpty {
            if files, task.state.terminal, task.replyRecovery == nil, current.state.terminal, current.replyRecovery == nil {
                ContactReplyReads.record(dataRoot: dataRoot, session: session, request: task.id, run: run,
                                         text: current.text, delivered: RangeSet())
            }
            return
        }
        guard let prose, !prose.isEmpty else { return }
        let start: Int
        if let byteOffset { start = byteOffset }
        else {
            guard offset >= 0,
                  let index = task.text.index(task.text.startIndex, offsetBy: offset, limitedBy: task.text.endIndex) else { return }
            start = task.text[..<index].utf8.count
        }
        let matched = Self.matchingPrefixBytes(prose.utf8, current.text.utf8.dropFirst(start))
        guard matched > 0 else { return }
        let range = start..<(start + matched)
        if current.state.terminal {
            ContactReplyReads.record(dataRoot: dataRoot, session: session, request: task.id, run: run,
                                     text: current.text, delivered: RangeSet(range))
        } else {
            records[task.id]?.draftCoverage.insert(contentsOf: range)
        }
    }

    static func matchingPrefixBytes(_ left: some Sequence<UInt8>, _ right: some Sequence<UInt8>) -> Int {
        var count = 0
        for (a, b) in zip(left, right) {
            if a != b { break }
            count += 1
        }
        return count
    }
    func queuedTurn(_ task: AgentContactTask, input: CodexCompletionTranscriptEvidence.SavedTurnInput) -> AgentContactTurn? {
        if let binding = task.bridgeInput {
            guard binding.principal.id == task.owner, let session = task.canonicalSession,
                  let locator = NativeAgentA2AWire.locator(task.id),
                  case .success(let attachments) = input.attachments else { return nil }
            var files: [AgentContactPart] = []
            for attachment in attachments {
                guard let bytes = Data(base64Encoded: attachment.base64) else { return nil }
                files.append(.file(name: attachment.name ?? "", mediaType: attachment.mime, bytes: bytes, metadata: .null))
            }
            return AgentContactTurn(taskID: task.id, context: task.context, requestID: locator.request,
                principal: binding.principal, parts: [.text(input.content)] + files, attribution: input.attribution,
                bindRun: { session, run in try await self.bindRun(task.id, session: session, run: run) },
                accepted: EnqueuedUserMessage(sessionId: session, runId: input.runId), bridgeInput: binding)
        }
        guard let session = task.canonicalSession, let locator = NativeAgentA2AWire.locator(task.id),
              let peer = (try? AgentPeerStore(dataRoot: dataRoot).list())?.first(where: { $0.id == task.owner }),
              let words = AgentBridgeSurface.message(inTurn: input.content),
              case .success(let attachments) = input.attachments else { return nil }
        let files: [AgentContactPart] = attachments.map {
            .file(name: $0.name ?? "", mediaType: $0.mime, bytes: Data(base64Encoded: $0.base64) ?? Data(), metadata: .null)
        }
        return AgentContactTurn(taskID: task.id, context: task.context, requestID: locator.request,
            principal: AgentBridgePrincipal(id: peer.id, peerID: peer.id, elevated: peer.elevationAllowed, displayName: peer.name),
            parts: [.text(words)] + files, attribution: input.attribution,
            bindRun: { session, run in try await self.bindRun(task.id, session: session, run: run) },
            accepted: EnqueuedUserMessage(sessionId: session, runId: input.runId), job: task.job)
    }
    func bindRun(_ id: String, session: String, run: String, awaitingInputCommit: Bool? = nil) throws {
        guard var record = records[id], !record.task.state.terminal else { throw AgentContactFailure.missing }
        record.task.canonicalSession = session
        record.task.canonicalRunID = run
        record.task.awaitingInputCommit = awaitingInputCommit
        try retain(record.task)
        records[id] = record
    }
    func canonicalReply(_ task: AgentContactTask) throws -> (outcome: AgentContactOutcome, approvals: Set<String>)? {
        guard let session = task.canonicalSession, let run = task.canonicalRunID,
              NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return nil }
        let url = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
        let fd = unsafe Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw AgentContactFailure(code: -32603, message: "The conversation could not be read") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = 64 * 1024 * 1024
        guard unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
            throw AgentContactFailure(code: -32603, message: "The conversation could not be reconciled")
        }
        var replies: [AgentContactOutcome] = []
        var approvals = task.approvalIDs ?? []
        var waitingOnPerson = false
        for line in data.split(separator: 10) {
            guard case .object(let row) = try JSONValue.parse(Data(line)),
                  row["sessionId"] == .string(session), row["runId"] == .string(run),
                  case .object(let metadata)? = row["metadata"] else { continue }
            if row["role"] == .string("tool"), let approval = metadata["approvalId"]?.stringValue {
                approvals.insert(approval)
            }
            if row["role"] == .string("tool"), metadata["resultStatus"] == .string("needs_input") { waitingOnPerson = true }
            guard row["role"] == .string("assistant"), metadata["outcomeObservation"] != nil else { continue }
            let reply = try MacChatTurnTranscriptProofReader.terminalReply(row, metadata: metadata, sessionId: session)
            let state: AgentContactTaskState
            switch reply.proof {
            case .completed: state = .completed
            case .canceled: state = .canceled
            case .failed: state = .failed
            case .incomplete, .waitingOnPerson:
                state = waitingOnPerson && !reply.completionMarked ? .inputRequired : .failed
            case .absent: continue
            case .unavailable: throw MacChatTurnTranscriptProofReaderError.invalidEvidence
            }
            guard let savedContent = reply.content else { throw MacChatTurnTranscriptProofReaderError.invalidEvidence }
            let commentaryBoundary: Int?
            if let raw = metadata["workingCommentaryChars"]?.foundationObject {
                guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue == Double(number.intValue) else {
                    throw AgentContactFailure(code: -32603, message: "The saved reply's commentary boundary is invalid")
                }
                commentaryBoundary = number.intValue
            } else { commentaryBoundary = nil }
            let content = ChatResponse.answerOnly(savedContent, workingCommentaryCharacters: commentaryBoundary)
            var parts: [AgentContactPart] = if task.bridgeInput == nil || task.job != nil {
                AgentContactRuntime.reportParts(content, taskID: task.id)
            } else {
                content.isEmpty ? [] : [.text(content)]
            }
            let detail: String? = switch state {
            case .failed: "The saved reply does not confirm that the work finished"
            case .inputRequired: "Waiting on the user: a card is up in NativeAgent. Send the next message once they answer."
            default: nil
            }
            var failures: [String] = []
            if task.job != nil {
                do {
                    let made = try AgentContactJob.fileParts(taskID: task.id, dataRoot: dataRoot, following: parts)
                    parts = made.parts
                    failures += made.failures
                } catch { failures.append("job files: \(error.localizedDescription)") }
            } else {
                for key in ["attachments", "outputFiles"] {
                    guard let raw = metadata[key] else { continue }
                    guard let attachments = raw.foundationObject as? [[String: Any]], attachments.count <= 64 else {
                        failures.append("Invalid saved \(key)"); continue
                    }
                    for (index, saved) in attachments.enumerated() {
                        do {
                            guard let type = saved["type"] as? String, let mime = saved["mime"] as? String,
                                  let path = saved["path"] as? String, !path.isEmpty else {
                                throw AgentContactFailure(code: -32603, message: "Invalid saved attachment")
                            }
                            let part = try AgentContactPart.output(.init(type: type, base64: "", mime: mime,
                                name: saved["name"] as? String, path: path), taskID: task.id)
                            if key == "outputFiles" {
                                guard let digest = saved["sha256"] as? String,
                                      case .file(_, _, let bytes, _) = part,
                                      SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
                                    throw AgentContactFailure(code: -32603, message: "The saved file changed")
                                }
                            }
                            parts.append(part)
                            guard try JSONSerialization.data(withJSONObject: parts.map(\.wire03)).count <= AgentContactPart.maximumOutputBytes else {
                                parts.removeLast()
                                throw AgentContactFailure(code: -32603, message: "Saved attachments exceed the reply limit")
                            }
                        } catch { failures.append("\(key)[\(index)]: \(error.localizedDescription)") }
                    }
                }
            }
            let recovery = failures.isEmpty ? nil : AgentContactReplyRecovery(source: url.path,
                detail: """
                    Saved reply files could not be recovered: \(failures.joined(separator: "; ")). Repair those files and read this task again; \
                    do not resend the work.
                    """)
            replies.append(.init(state: state, parts: parts, detail: detail, replyRecovery: recovery))
        }
        guard replies.count <= 1 else { throw AgentContactFailure(code: -32603, message: "The conversation has ambiguous completion records") }
        if replies.isEmpty, let silence = try TurnRunner.silentTurn(dataRoot: dataRoot, sessionId: session, runId: run) {
            return (.init(state: .completed, parts: [],
                toolResult: .object(["status": .string("completed"), "silence": .string(silence)])), [])
        }
        if let terminal = replies.first, terminal.state == .canceled {
            return (terminal, [])
        }
        if !approvals.isEmpty {
            return (.init(state: .inputRequired, parts: replies.first?.parts ?? [],
                detail: "Waiting for the user to answer the permission card", replyRecovery: replies.first?.replyRecovery), approvals)
        }
        return replies.first.map { ($0, approvals) }
    }
}
