import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ApprovalInbox.swift` | Checked approval authority; its decision experience is born as a matter with its doors, then only appended |



public enum ApprovalInboxError: Error, Equatable, LocalizedError {
    case notFound(String)
    case alreadyResolved(id: String, status: String)
    case malformedResponse(String)
    case unavailable(underlying: String)
    case resolutionNotAuthorized(id: String, reason: String)
    case queueFull(pending: Int, cap: Int)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): "Approval \(id) was not found. Refresh the request before continuing."
        case .alreadyResolved(let id, let status): "Approval \(id) is already \(status)."
        case .malformedResponse(let detail): "Approval storage is malformed: \(detail). Repair the retained approval store before continuing."
        case .unavailable(let detail): "Approval storage is unavailable: \(detail). Restore access to the approval store before continuing."
        case .resolutionNotAuthorized(_, let reason): reason
        case .queueFull(let pending,
            let cap): "Approval queue is full (\(pending) retained requests, limit \(cap)). Settle outstanding requests before filing another."
        }
    }
}

public extension ApprovalInbox {
    @discardableResult
    func resolve(
        _ id: String,
        decision: ApprovalDecision,
        decidedBy: String
    ) async throws -> ApprovalRecord {
        try await resolve(
            id,
            decision: decision,
            provenance: .local(decidedBy: decidedBy)
        )
    }
}
public actor ApprovalInbox {
    public nonisolated let root: URL
    nonisolated static let hardLocalOnlyActions: Set<String> = [
        "agent.acp.permission",
        "backup_restore",
        "memory.update",
        "memory.delete",
        "memory.proposal.approve",
        "memory.proposal.reject",
        "improvement.promote",
        "improvement.revert",
        "autonomy.promote",
    ]
    public nonisolated static let ownerReviewActions: Set<String> = [
        "rem.proposal",
        "care.life",
        "memory.kind_backfill",
        ApprovalInbox.skillScriptInstallAction,
    ]
    private let telegramDoor: @Sendable () throws -> Door?
    private let partBinding: AppActionBinding.PartLookup
    public init(root: URL, partBinding: @escaping AppActionBinding.PartLookup, telegramDoor: @escaping @Sendable () throws -> Door?) {
        self.root = root
        self.partBinding = partBinding
        self.telegramDoor = telegramDoor
    }
    public nonisolated var approvalsPath: URL { Self.approvalsPath(root: root) }
    public nonisolated func pendingUnlocked() throws -> [ApprovalRecord] {
        try readContinuations(Self.loadApprovalsChecked(at: approvalsPath).records.filter { $0.state == .pending })
    }
    public nonisolated func recordsUnlocked() throws -> [ApprovalRecord] {
        try readContinuations(Self.loadApprovalsChecked(at: approvalsPath).records)
    }
    public nonisolated func decisionSettledUnlocked(_ id: String) throws -> Bool {
        let stored = try Self.loadApprovalsChecked(at: approvalsPath).records
        let record = try current(id, stored.first { $0.id == id })
        guard record.state.isTerminal else { return false }
        return record.approvalDecision != .approved || record.executedAction != nil
    }
    private func storedRecords() async throws -> [ApprovalRecord] {
        try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] in
            try Self.loadApprovalsChecked(at: approvalsPath).records
        }
    }
    private nonisolated func current(_ id: String, _ record: ApprovalRecord?) throws -> ApprovalRecord {
        let life = try DataRootLife.current(in: root)
        guard let record else { throw ApprovalInboxError.notFound(id) }
        return Self.readRecord(record, lifeID: life)
    }
    public func list(filter: ApprovalFilter) async throws -> [ApprovalRecord] {
        let stored = try await storedRecords()
        let matches = filter == .all ? stored : stored.filter { record in
            if let status = filter.status, record.status != status { return false }
            if let action = filter.action, !ExecutionEventVocabulary.matches(record.action, action) { return false }
            return true
        }
        return try readContinuations(matches).sorted { $0.createdAt > $1.createdAt }
    }
    public func get(_ id: String) async throws -> ApprovalRecord {
        let stored = try await storedRecords()
        return try current(id, stored.first { $0.id == id })
    }
    public func standing(_ id: String) async throws -> ApprovalRecord {
        let stored = try await storedRecords()
        return try current(id, Self.standing(id, in: stored))
    }
    @discardableResult
    public func create(_ body: JSONValue, turn: Turn?, handsBack: Bool = false) async throws -> ApprovalRecord {
        try await createOrTouchPending(body, turn: turn, handsBack: handsBack, matchesPending: { _ in false }).record
    }
    @discardableResult
    public func createOrTouchPending(
        _ body: JSONValue,
        turn: Turn?,
        handsBack: Bool = false,
        matchesPending: @escaping @Sendable (ApprovalRecord) -> Bool
    ) async throws -> (record: ApprovalRecord, created: Bool) {
        let outcome = try await Self._createOrTouchPendingImpl(
            body: body,
            turn: turn, handsBack: handsBack,
            lifeID: try DataRootLife.current(in: root),
            matchesPending: matchesPending,
            approvalsPath: approvalsPath,
            now: Date()
        )
        if outcome.created {
            await ApprovalLifecycleBus.shared.publish(.init(phase: .requested, record: outcome.record))
        }
        await recordProjection(outcome.record).value
        await announce(outcome.gaveWay)
        return (outcome.record, outcome.created)
    }
    func announce(_ answered: [ApprovalRecord]) async {
        await settle {
            for record in answered {
                await self.recordProjection(record).value
                await ApprovalLifecycleBus.shared.publish(.init(phase: .resolved, record: record))
            }
        }
    }
    @discardableResult
    private func recordProjection(_ record: ApprovalRecord) -> Task<Void, Never> {
        settleHeards(record)
        return ExperienceStore.record(root, record.id, Self.projection(record, dataRoot: root, telegramDoor: telegramDoor))
    }
    private func settleHeards(_ record: ApprovalRecord) {
        guard record.status != "pending", record.replacedBy == nil, case .object(let payload) = record.payload else { return }
        let heards: [JSONValue] = if case .array(let waiting)? = payload["waitingHeards"] { waiting } else { [] }
        let settle: ExperienceStore.Change = .obligation(key: "answer", phase: .accepted,
            evidence: .init(source: "workflows/approvals/requests.json", id: record.id))
        for case .string(let heard) in heards {
            ExperienceStore.record(root, heard, [.append([settle], to: heard, open: true)])
        }
    }
    public func decisionsForREM() async throws -> [String: Experience] {
        let records = try await list(filter: ApprovalFilter(action: "rem.proposal"))
        var decisions: [String: Experience] = [:]
        for record in records {
            guard case .object(let payload) = record.payload,
                  case .object(let proposal)? = payload["proposal"],
                  case .string(let id)? = proposal["id"], decisions[id] == nil else { continue }
            decisions[id] = record.decisionExperience(dataRoot: root)
        }
        return decisions
    }
    private static func projection(_ record: ApprovalRecord, dataRoot: URL, telegramDoor: () throws -> Door?) -> [ExperienceStore.Write] {
        let matter = record.matter(dataRoot: dataRoot)
        let projection = record.decisionExperience(matter)
        var doors: [Door] = []
        if !record.isAgentsOwnDecision {
            do { doors = try record.personDoors(dataRoot: dataRoot, telegramDoor: telegramDoor) }
            catch {
                doors = Door.person(thread: nil)
                nativeLog("[approval] Not every door of approval %@ could be read; its card has the ones that need no reading: %@", record.id,
                          error.localizedDescription)
            }
        }
        var born = matter.born(doors: doors)
        if record.isAgentsOwnDecision { born.addressedTo = [] }
        let writes: [ExperienceStore.Write] = [.begin(born, once: true)]
        var changes = projection.cause.map(ExperienceStore.Change.cause)
        if let face = projection.face { changes.append(.face(face)) }
        changes += projection.claims.map(ExperienceStore.Change.claim)
        guard let outcome = projection.outcome else { return writes + [.append(changes, to: record.id)] }
        guard let evidence = projection.owes["decide"]?.evidence else {
            nativeLog("[approval] Approval %@ is missing decision evidence.", record.id)
            return writes
        }
        return writes + [.matter(record.id, ForPerson.Close(changes: changes, accepted: evidence, outcome: outcome))]
    }
    private static func _createOrTouchPendingImpl(
        body: JSONValue,
        turn: Turn?,
        handsBack: Bool,
        lifeID: String,
        matchesPending: @Sendable (ApprovalRecord) -> Bool,
        approvalsPath: URL,
        now: Date
    ) async throws -> (record: ApprovalRecord, created: Bool, gaveWay: [ApprovalRecord]) {
      return try await DurableFiles.withFileLock(approvalsPath) {
        let saved = try Self.loadApprovalsChecked(at: approvalsPath)
        var items = saved.rows
        let pending = saved.records.enumerated().filter { $0.element.status == "pending" }
        var standing = pending.first { matchesPending($0.element) }, made: ApprovalRecord?
        if standing == nil {
            let asking = try Self.makeApprovalRecord(body: body, now: now, turn: turn, handsBack: handsBack)
            standing = pending.first { $0.element.isAsking(asking) }
            made = asking
        }
        if let standing, case .object(var row) = items[standing.offset] {
            row["lastRequestedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(now))
            guard let touched = ApprovalRecord(json: .object(row)) else {
                throw ApprovalInboxError.malformedResponse("approval \(standing.element.id) could not be read back")
            }
            items[standing.offset] = .object(row)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
            return (touched, false, [])
        }
        guard var approval = made else { throw ApprovalInboxError.malformedResponse("the standing approval is not a record") }
        let gaveWay = try await Self.giveWay(pending.map { ($0.offset, $0.element) }, to: &approval, in: &items, lifeID: lifeID, now: now)
        items.insert(approval.toJSON(forStorage: true), at: 0)
        let capped = try Self.cappedEvictingTerminalRows(items, cap: Self.storedApprovalCap, now: now, lifeID: lifeID)
        try await DurableFiles.writeJSON(.array(capped), to: approvalsPath)
        return (approval, true, gaveWay)
      }
    }
    @discardableResult
    public func resolve(
        _ id: String,
        decision: ApprovalDecision,
        provenance: ApprovalResolutionProvenance, scope: String? = nil, shown: ShownRequest? = nil
    ) async throws -> ApprovalRecord {
        let lifeID = try DataRootLife.current(in: root)
        let record = try await Self._resolveImpl(
            id: id, decision: decision,
            provenance: provenance, scope: scope, shown: shown, partBinding: partBinding,
            lifeID: lifeID,
            approvalsPath: approvalsPath,
            now: Date()
        )
        await announce([record])
        return record
    }
    private static func makeApprovalRecord(body: JSONValue, now: Date, turn: Turn?, handsBack: Bool) throws -> ApprovalRecord {
        if handsBack { throw SkillRunContext.HandBack("an approval") }
        let bodyObj: [String: JSONValue]
        if case .object(let obj) = body {
            bodyObj = obj
        } else {
            bodyObj = [:]
        }
        var payload: JSONValue
        if case .object = bodyObj["payload"] ?? .null {
            payload = bodyObj["payload"] ?? .object([:])
        } else {
            payload = .object([:])
        }
        let action = codepointPrefix(pyStr(bodyObj["action"], fallback: "unknown"), 120)
        let rawPayloadPreview: String
        if case .string(let s)? = bodyObj["payloadPreview"],
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawPayloadPreview = s
        } else {
            rawPayloadPreview = ApprovalWords.call(tool: action, input: payload.objectValue?["input"] ?? payload).says
        }
        if let id = turn?.hostCallID, case .object(var fields) = payload {
            fields["hostCallID"] = .string(id.uuidString)
            payload = .object(fields)
        }
        let executableReview = Self.requiresExecutableReview(action: action)
        let previewLimit = executableReview ? Self.skillScriptPreviewLimit : 4000
        guard !executableReview || rawPayloadPreview.count <= previewLimit else {
            throw ApprovalInboxError.malformedResponse("the script is too long to show whole on the card")
        }
        let payloadPreview = String(rawPayloadPreview.prefix(previewLimit))
        let isHardLocalOnly = Self.hardLocalOnlyActions.contains(action)
        let isOwnerReview = Self.ownerReviewActions.contains(action)
        let declaredRemoteResolvable = bodyObj["remoteResolvable"]?.boolValue
        let remoteResolvable: Bool
        if isHardLocalOnly {
            remoteResolvable = false
        } else if isOwnerReview {
            remoteResolvable = true
        } else if let declaredRemoteResolvable {
            remoteResolvable = declaredRemoteResolvable
        } else {
            remoteResolvable = false
        }
        let localOnly: Bool
        if isHardLocalOnly {
            localOnly = true
        } else if isOwnerReview {
            localOnly = false
        } else if let declared = bodyObj["localOnly"]?.boolValue {
            localOnly = declared
        } else {
            localOnly = !remoteResolvable
        }
        guard localOnly == !remoteResolvable else {
            throw ApprovalInboxError.malformedResponse(
                "approval authority fields contradict each other"
            )
        }
        let stamp = NativeTimestampFormat.fractionalUTCOffset(now)
        var approval = ApprovalRecord(
            id: UUID().uuidString.lowercased(),
            title: codepointPrefix(strip(pyStr(bodyObj["title"], fallback: "Approval required")), 160),
            action: action,
            risk: pyStr(bodyObj["risk"], fallback: "medium"),
            reason: codepointPrefix(strip(pyStr(bodyObj["reason"], fallback: "")), 1000),
            state: .pending,
            payload: payload,
            payloadPreview: payloadPreview,
            createdAt: stamp,
            resolvedAt: nil,
            decision: nil,
            remoteResolvable: remoteResolvable,
            localOnly: localOnly
        )
        approval.cause = turn?.id
        guard !Self.strip(approval.action).isEmpty, !Self.strip(approval.title).isEmpty else {
            throw ApprovalInboxError.malformedResponse("approval title and action must be nonblank")
        }
        try Self.validateApprovalRows([approval.toJSON(forStorage: true)])
        return approval
    }
    private static func _resolveImpl(
        id: String,
        decision: ApprovalDecision,
        provenance: ApprovalResolutionProvenance, scope: String?, shown: ShownRequest?,
        partBinding: @escaping AppActionBinding.PartLookup,
        lifeID: String,
        approvalsPath: URL,
        now: Date
    ) async throws -> ApprovalRecord {
      return try await DurableFiles.withFileLock(approvalsPath) {
        let checked = try Self.loadApprovalsChecked(at: approvalsPath)
        guard let index = checked.records.firstIndex(where: { $0.id == id }),
              case .object(let row) = checked.rows[index] else { throw ApprovalInboxError.notFound(id) }
        let record = checked.records[index]
        try Self.validateResolutionAuthority(provenance, record: record, parts: partBinding)
        guard !record.state.isTerminal else { throw ApprovalInboxError.alreadyResolved(id: id, status: record.status) }
        if let shown, try shown != record.shownRequest() { throw ShownRequest.changed(id) }
        var mutated = checked.rows
        mutated[index] = .object(Self.answered(row, decision: decision, provenance: provenance, scope: scope, lifeID: lifeID, now: now))
        guard let resolved = ApprovalRecord(json: mutated[index]) else {
            throw ApprovalInboxError.malformedResponse("could not re-parse mutated record")
        }
        try await DurableFiles.writeJSON(.array(mutated), to: approvalsPath)
        return resolved
      }
    }
    public func markRunning(_ id: String, running: Bool = true, unfinished words: String? = nil, at now: Date = Date()) async throws {
        let marked = try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] () -> ApprovalRecord? in
            var items = try Self.loadApprovalRowsChecked(at: approvalsPath)
            guard let index = items.firstIndex(where: { $0.objectValue?["id"] == .string(id) }),
                  case .object(var object) = items[index], object["executedAction"] == nil,
                  object["decision"] == .string(ApprovalDecision.approved.rawValue)
                    || words != nil && object["status"] == .string(ApprovalRecord.State.resolved.rawValue) else { return nil }
            object["running_since"] = running ? .string(NativeTimestampFormat.fractionalUTCOffset(now)) : nil
            object["detail"] = words.map(JSONValue.string)
            items[index] = .object(object)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
            return ApprovalRecord(json: .object(object))
        }
        if let marked { await recordProjection(marked).value }
    }

    @discardableResult
    public func annotateExecution(
        _ id: String,
        executedAction: JSONValue,
        detail: String,
        result: JSONValue? = nil,
        onlyIfMissing: Bool = false
    ) async throws -> ApprovalRecord {
        let (record, written) = try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath, root] () -> (ApprovalRecord, Bool) in
            let checked = try Self.loadApprovalsChecked(at: approvalsPath)
            guard let index = checked.records.firstIndex(where: { $0.id == id }),
                  case .object(var object) = checked.rows[index] else { throw ApprovalInboxError.notFound(id) }
            if onlyIfMissing {
                let current = try Self.readRecord(checked.records[index], lifeID: DataRootLife.current(in: root))
                if current.executedAction != nil { return (current, false) }
            }
            object["executedAction"] = executedAction
            object["detail"] = .string(detail)
            object["running_since"] = nil
            guard var annotated = ApprovalRecord(json: .object(object)) else {
                throw ApprovalInboxError.malformedResponse("could not re-parse annotated approval record")
            }
            if await ApprovalLifecycleBus.shared.awaitsHostReply(annotated) {
                var state = annotated.chatContinuation?.objectValue ?? [:]
                state["done"] = .bool(true)
                state["settlement"] = .string("host_reply")
                annotated.chatContinuation = .object(state)
                object["chatContinuation"] = annotated.chatContinuation
            }
            var mutated = checked.rows
            mutated[index] = .object(object)
            try await DurableFiles.writeJSON(.array(mutated), to: approvalsPath)
            return (annotated, true)
        }
        guard written else { return record }
        let settled = try current(id, record)
        await recordProjection(settled).value
        await ApprovalLifecycleBus.shared.publish(.init(phase: .executed, record: settled,
            result: result ?? executedAction))
        return settled
    }

    package nonisolated func withUnsavedResult(_ record: ApprovalRecord) -> ApprovalRecord {
        guard record.executedAction == nil,
              let unsaved = ApprovalExecutionOwners.shared.settlement(root: root, approvalID: record.id) else { return record }
        var told = record
        told.executedAction = unsaved.action
        told.detail = unsaved.detail
        told.resultUnsaved = true
        return told
    }

    package func showCard(_ id: String) async {
        await ExperienceStore.record(root, id, made: { [self] in
            let record = withUnsavedResult(try await get(id))
            await settleHeards(record)
            return Self.projection(record, dataRoot: root, telegramDoor: telegramDoor)
        }).value
    }

    public nonisolated static func defaultDataRoot() -> URL {
        PersistenceCore.defaultDataRoot()
    }
}
