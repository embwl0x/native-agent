import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import NativeAgentCore
import PersistenceCore
import CoreFoundation
import SenseCore
// Blueprint: | `AgentContactTasks+Replies.swift` | Recover contact tasks in conversation order, retain caller results and account for exact reply reads. |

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
    public func recoverContactTasks() async {
        var open: [AgentContactTask] = []
        do { open = try retainedTasksAwaitingRecovery() }
        catch {
            nativeLog("Contact tasks accepted before the restart could not be read: %@",
                error.localizedDescription)
        }
        var backlog: [AgentContactTask] = []
        for (session, tasks) in Dictionary(grouping: open.filter { !$0.state.terminal && $0.canonicalRunID != nil }, by: { $0.canonicalSession ?? "" })
            where !session.isEmpty {
            let inputs: [CodexCompletionTranscriptEvidence.SavedTurnInput]
            do { inputs = try await CodexCompletionTranscriptEvidence.savedTurnInputs(dataRoot: dataRoot, sessionId: session) }
            catch {
                let detail = "The app restarted before the turn finished, and its conversation could not be read: \(error.localizedDescription) "
                    + "How far it got is not known. Do not resend automatically."
                for task in tasks { unrestored[task.id] = detail }
                continue
            }
            let place = Dictionary(inputs.enumerated().map { ($1.runId, $0) }, uniquingKeysWith: { first, _ in first })
            let said = tasks.filter { place[$0.canonicalRunID ?? ""] != nil }.sorted { place[$0.canonicalRunID!]! < place[$1.canonicalRunID!]! }
            var queued: [String: AgentContactTurn] = [:]
            for task in said {
                let input = inputs[place[task.canonicalRunID!]!]
                guard input.awaitingConsumption else { continue }
                do {
                    guard let turn = try queuedTurn(task, input: input) else {
                        throw AgentContactFailure(code: -32603, message: "Its exact sender, words or files are not there.")
                    }
                    queued[task.id] = turn
                } catch {
                    unrestored[task.id] = "The app restarted before this message was taken up, and it could not be picked up again: "
                        + error.localizedDescription + " Nothing ran. Send it again."
                }
            }
            await TurnAdmission.shared.restore(sessionID: session, runs: said.compactMap(\.canonicalRunID))
            restoredInput.merge(queued) { _, current in current }
            backlog += said
        }
        launchRecovered = true
        await TurnAdmission.shared.restorationComplete()
        for (id, record) in records where record.worker == nil && record.task.detail == Self.recovering {
            records.removeValue(forKey: id); order.removeAll { $0 == id }
        }
        for task in open {
            do { _ = try get(task.id, owner: task.owner) }
            catch {
                let why = error.localizedDescription
                nativeLog("Contact task %@ is not picked up yet: %@", task.id, why)
                if records[task.id] == nil { waitingPickup[task.id] = why }
            }
        }
        for task in backlog where !resuming.contains(task.id) {
            await TurnAdmission.shared.withdraw(sessionID: task.canonicalSession!, runID: task.canonicalRunID!)
        }
        restoredInput = restoredInput.filter { waitingPickup[$0.key] != nil }
        unrestored = unrestored.filter { waitingPickup[$0.key] != nil }
        Fault.moved(.contacts)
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
        guard var task = try retainedTask(id: id, owner: owner) else { throw AgentContactFailure.missing }
        try task.projectRestoredState(currentLife: DataRootLife.current(in: dataRoot))
        if task.needsReplyRecovery {
            if restoredInput[id] != nil { task.awaitingInputCommit = nil }
            var checkpointed = false
            if let session = task.canonicalSession, let run = task.canonicalRunID {
                checkpointed = try TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run)
            }
            var queued: AgentContactTurn?, resumes = false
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
                    resumes = true
                }
            } else if let turn = restoredInput[id] {
                queued = turn
                task.state = .working
                task.detail = "Queued in the conversation behind the turn ahead of it"
            } else if !launchRecovered, task.canonicalRunID != nil {
                task.state = .working
                task.detail = Self.recovering
            } else {
                task.state = .failed
                task.detail = unrestored[id] ?? Self.restartedBeforeReply
            }
            task.updated = Date()
            if task.needsReplyRecovery { try makeRoom() }
            try retain(task)
            if task.needsReplyRecovery {
                records[id] = Record(task: task)
                order.append(id)
                scheduleApprovalRefresh()
                if let queued {
                    let runner = self.runner
                    startWorker(id) { try await runner(queued) { progress in await self.progress(id, progress) } }
                }
                if queued != nil || resumes { resuming.insert(id) }
            }
            restoredInput[id] = nil
            if waitingPickup.removeValue(forKey: id) != nil { Fault.moved(.contacts) }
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
            if recovered.outcome.state == .completed {
                task.state = .completed
                task.detail = recovered.outcome.detail
                task.failure = nil
            }
            task.updated = Date()
            try retain(task)
            records[task.id]?.task = task
        } catch {
            let cause = error.localizedDescription
            task.replyRecovery = AgentContactReplyRecovery(source: DataRootPaths.transcriptSource(session),
                detail: "The saved reply could not be recovered. \(cause) Do not resend the work.")
        }
        return task
    }
    private func retainCompletionReplies(_ task: AgentContactTask) throws {
        for (artifactID, part) in task.delegatedCompletions ?? [:] {
            guard case .text(let text) = part else { continue }
            var completion = AgentContactTask(id: "na3.\(task.context).\(artifactID)", context: task.context, owner: task.owner)
            completion.lifeID = task.lifeID
            guard try retainedTask(id: completion.id, owner: completion.owner) == nil else { continue }
            completion.state = .completed
            completion.text = text
            completion.parts = [part]
            completion.canonicalSession = task.canonicalSession
            completion.updated = task.updated
            try retain(completion)
        }
    }
    nonisolated func recordReplyFetch(_ task: AgentContactTask, prose: String?, files: Bool, artifact: ContactReplyReads.Artifact? = nil) {
        guard task.state == .completed, !task.hasExpiredReplyPayload else { return }
        if let artifact {
            let hasFiles = task.parts.contains(where: \.isAttachment) || task.delegatedCompletions?.isEmpty == false
            guard task.text.isEmpty ? hasFiles && task.replyRecovery == nil : artifact.prose,
                  let session = task.canonicalSession, let run = task.canonicalRunID,
                  ContactReplyReads.record(dataRoot: dataRoot, session: session, request: task.id, run: run, artifact: artifact) else { return }
        }
        AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: task.owner, outbound: true)
        if artifact == nil {
            guard task.text.isEmpty ? (files && task.replyRecovery == nil) : prose?.utf8.elementsEqual(task.text.utf8) == true else { return }
            task.answerReceipt(dataRoot)()
        }
        AgentContactHeldResponse.received(task, dataRoot: dataRoot)
    }

    func queuedTurn(_ task: AgentContactTask, input: CodexCompletionTranscriptEvidence.SavedTurnInput) throws -> AgentContactTurn? {
        guard let session = task.canonicalSession, let locator = NativeAgentA2AWire.locator(task.id) else { return nil }
        let principal: AgentBridgePrincipal
        let words: String
        if let binding = task.bridgeInput {
            guard binding.principal.id == task.owner else { return nil }
            principal = binding.principal
            words = input.content
        } else {
            guard let peer = (try? AgentPeerStore(dataRoot: dataRoot).list())?.first(where: { $0.id == task.owner }),
                  let message = AgentBridgeSurface.message(inTurn: input.content) else { return nil }
            principal = AgentBridgePrincipal(id: peer.id, peerID: peer.id, elevated: peer.elevationAllowed, displayName: peer.name)
            words = message
        }
        var parts: [AgentContactPart] = [.text(words)]
        for attachment in try input.attachments.get() {
            guard let bytes = TurnRunner.attachmentData(attachment, root: dataRoot)?.data else { return nil }
            parts.append(.file(name: attachment.name ?? "", mediaType: attachment.mime, bytes: bytes, metadata: .null))
        }
        return AgentContactTurn(taskID: task.id, context: task.context, requestID: locator.request,
            principal: principal, parts: parts, attribution: input.attribution,
            bindRun: { session, run in try await self.bindRun(task.id, session: session, run: run) },
            accepted: EnqueuedUserMessage(sessionId: session, runId: input.runId), bridgeInput: task.bridgeInput, job: task.job)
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
        let url = DataRootPaths.liveTranscript(session, in: dataRoot)
        let saved: StandingTranscript?
        do { saved = try StandingTranscripts.whole(session, at: url, keeping: false) }
        catch { throw AgentContactFailure(code: -32603, message: "The conversation could not be read") }
        guard let saved else { return nil }
        var replies: [AgentContactOutcome] = []
        var approvals = task.approvalIDs ?? []
        var waitingOnPerson = false
        for line in saved.lines {
            switch line.fault?.kind {
            case .unreadable, .blank, .malformed: throw AgentContactFailure(code: -32603, message: "The conversation could not be reconciled")
            case nil, .empty, .loose, .misshapen: break
            }
            guard let held = line.row, held.savedRunID == run, held.row.savedSession == session,
                  case let row = try held.opened(), case .object(let metadata)? = row["metadata"] else { continue }
            if held.role == "user", let reader = try MessageDelivery.joined(held, root: dataRoot) {
                var outcome = ClaudeBridgeMessageRuntime.steeredOutcome(reader)
                outcome.toolResult = try task.resolvingSteer(outcome.toolResult, in: asked)
                replies.append(outcome)
            }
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
                      number.doubleValue == Double(number.intValue), (0...savedContent.count).contains(number.intValue) else {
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
            var files: [MultimodalAttachment] = []
            for key in task.job == nil ? ["attachments", "outputFiles"] : ["attachments"] {
                guard let raw = metadata[key] else { continue }
                guard let attachments = raw.foundationObject as? [[String: Any]] else {
                    failures.append("Invalid saved \(key)"); continue
                }
                for (index, saved) in attachments.enumerated() {
                    guard let type = saved["type"] as? String, let mime = saved["mime"] as? String,
                          let path = saved["path"] as? String, !path.isEmpty else {
                        failures.append("\(key)[\(index)]: Invalid saved attachment"); continue
                    }
                    var written = Data()
                    if key == "outputFiles" {
                        guard let bytes = try? DurableFiles.openRegularFeed(URL(fileURLWithPath: path)).readToEnd() ?? Data(),
                              SHA256Hex.of(bytes) == saved["sha256"] as? String else {
                            failures.append("\(key)[\(index)]: The saved file changed"); continue
                        }
                        written = bytes
                    }
                    files.append(.init(type: type, base64: written.base64EncodedString(), mime: mime, name: saved["name"] as? String, path: path,
                                       wordsBefore: (saved["wordsBefore"] as? NSNumber)?.intValue))
                }
            }
            let carried = AgentContactPart.carrying(parts, files, after: savedContent.prefix(max(0, commentaryBoundary ?? 0)),
                                                    taskID: task.id, here: task.bridgeInput != nil && task.job == nil,
                                                    jobFolder: task.job.map { _ in AgentContactJob.folder(taskID: task.id, dataRoot: dataRoot) })
            parts = carried.parts
            failures += carried.failures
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

extension AgentContactTask {
    func answerReceipt(_ root: URL) -> @Sendable () -> Void {
        guard let session = canonicalSession, let run = canonicalRunID else { return {} }
        return { [id, text] in
            ContactReplyReads.record(dataRoot: root, session: session, request: id, run: run,
                                     text: text, delivered: RangeSet(0..<text.utf8.count))
        }
    }
}
