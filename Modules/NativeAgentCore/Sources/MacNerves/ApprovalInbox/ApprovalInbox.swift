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
        try recordsUnlocked().filter { $0.status == "pending" }
    }
    public nonisolated func recordsUnlocked() throws -> [ApprovalRecord] {
        try readContinuations(Self.loadApprovalsChecked(at: approvalsPath).records)
    }
    public nonisolated func decisionSettledUnlocked(_ id: String) throws -> Bool {
        guard let record = try recordsUnlocked().first(where: { $0.id == id }) else {
            throw ApprovalInboxError.notFound(id)
        }
        guard record.status != "pending" else { return false }
        return record.decision != "approved" || record.executedAction != nil
    }
    public func list(filter: ApprovalFilter) async throws -> [ApprovalRecord] {
        let stored = try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] in
            try Self.loadApprovalsChecked(at: approvalsPath).records
        }
        let records = try readContinuations(stored)
        let sorted = records.sorted { lhs, rhs in
            lhs.createdAt > rhs.createdAt
        }
        return sorted.filter { record in
            if let s = filter.status, record.status != s { return false }
            if let a = filter.action, !ExecutionEventVocabulary.matches(record.action, a) {
                return false
            }
            return true
        }
    }
    public func get(_ id: String) async throws -> ApprovalRecord {
        let records = try await list(filter: .all)
        guard let match = records.first(where: { $0.id == id }) else {
            throw ApprovalInboxError.notFound(id)
        }
        return match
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
        matchesPending: @escaping @Sendable (JSONValue) -> Bool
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
        return (outcome.record, outcome.created)
    }
    @discardableResult
    private func recordProjection(_ record: ApprovalRecord) -> Task<Void, Never> {
        let projection = ExperienceStore.record(root, record.id, Self.projection(record, dataRoot: root, telegramDoor: telegramDoor))
        guard record.status != "pending", case .object(let payload) = record.payload else { return projection }
        let heards: [JSONValue] = if case .array(let waiting)? = payload["waitingHeards"] { waiting } else { [] }
        let settle: ExperienceStore.Change = .obligation(key: "answer", phase: .accepted,
            evidence: .init(source: "workflows/approvals/requests.json", id: record.id))
        for case .string(let heard) in heards {
            ExperienceStore.record(root, heard, [.append([settle], to: heard, open: true)])
        }
        return projection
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
        let projection = record.decisionExperience(dataRoot: dataRoot)
        var writes: [ExperienceStore.Write] = []
        do {
            let doors = record.isAgentsOwnDecision ? [] : try record.personDoors(dataRoot: dataRoot, telegramDoor: telegramDoor)
            var born = record.matter(dataRoot: dataRoot).born(doors: doors)
            if record.isAgentsOwnDecision { born.addressedTo = [] }
            writes.append(.begin(born, once: true))
        } catch {
            nativeLog("[approval] Approval %@'s doors are unreadable; only an existing decision record is appended: %@", record.id,
                      error.localizedDescription)
        }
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
        matchesPending: @Sendable (JSONValue) -> Bool,
        approvalsPath: URL,
        now: Date
    ) async throws -> (record: ApprovalRecord, created: Bool) {
      return try await DurableFiles.withFileLock(approvalsPath) {
        var items = try Self.loadApprovalRowsChecked(at: approvalsPath)
        let stamp = NativeTimestampFormat.fractionalUTCOffset(now)
        for (idx, item) in items.enumerated() {
            guard case .object(var obj) = item else { continue }
            guard case .string("pending") = obj["status"] ?? .null else { continue }
            guard matchesPending(obj["payload"] ?? .object([:])) else { continue }
            obj["lastRequestedAt"] = .string(stamp)
            if case .object(let asked) = body, case .object(let request)? = asked["payload"],
               case .object(let origin)? = request["origin"], case .string(let heard)? = origin["answerExperienceID"],
               case .object(var payload)? = obj["payload"] {
                let first: JSONValue? = if case .object(let kept)? = payload["origin"] { kept["answerExperienceID"] } else { nil }
                var waiting: [JSONValue] = if case .array(let ids)? = payload["waitingHeards"] { ids } else { [] }
                if first != .string(heard), !waiting.contains(.string(heard)) {
                    waiting.append(.string(heard))
                    payload["waitingHeards"] = .array(waiting)
                    obj["payload"] = .object(payload)
                }
            }
            guard let touched = ApprovalRecord(json: .object(obj)) else { continue }
            items[idx] = .object(obj)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
            return (touched, false)
        }
        let approval = try Self.makeApprovalRecord(body: body, now: now, turn: turn, handsBack: handsBack)
        items.insert(approval.toJSON(forStorage: true), at: 0)
        let capped = try Self.cappedEvictingTerminalRows(items, cap: Self.storedApprovalCap, now: now, lifeID: lifeID)
        try await DurableFiles.writeJSON(.array(capped), to: approvalsPath)
        return (approval, true)
      }
    }
    @discardableResult
    public func resolve(
        _ id: String,
        decision: ApprovalDecision,
        provenance: ApprovalResolutionProvenance, scope: String? = nil
    ) async throws -> ApprovalRecord {
        let lifeID = try DataRootLife.current(in: root)
        let record = try await Self._resolveImpl(
            id: id, decision: decision,
            provenance: provenance, scope: scope, partBinding: partBinding,
            lifeID: lifeID,
            approvalsPath: approvalsPath,
            now: Date()
        )
        await settle {
            await self.recordProjection(record).value
            await ApprovalLifecycleBus.shared.publish(.init(phase: .resolved, record: record))
        }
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
            title: codepointPrefix((turn?.requester.map { $0 + ApprovalRecord.askerSeparator } ?? "")
                + strip(pyStr(bodyObj["title"], fallback: "Approval required")), 160),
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
        provenance: ApprovalResolutionProvenance, scope: String?, partBinding: @escaping AppActionBinding.PartLookup,
        lifeID: String,
        approvalsPath: URL,
        now: Date
    ) async throws -> ApprovalRecord {
      return try await DurableFiles.withFileLock(approvalsPath) {
        let items = try Self.loadApprovalRowsChecked(at: approvalsPath)
        var mutated: [JSONValue] = items
        var resolvedRecord: ApprovalRecord?
        for (idx, item) in items.enumerated() {
            guard case .object(var obj) = item else { continue }
            guard case .string(let recordId) = obj["id"] ?? .null, recordId == id else { continue }
            try Self.validateResolutionAuthority(provenance, row: obj, id: id, parts: partBinding)
            let currentStatus: String = {
                if case .string(let s) = obj["status"] ?? .null { return s }
                return ""
            }()
            if ApprovalRecord.State(rawValue: currentStatus)?.isTerminal == true {
                throw ApprovalInboxError.alreadyResolved(id: id, status: currentStatus)
            }
            obj["scope"] = scope.map(JSONValue.string)
            obj["status"] = .string(ApprovalRecord.State.resolved.rawValue)
            obj["decision"] = .string(decision.rawValue)
            obj["resolvedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(now))
            obj["decidedBy"] = .string(provenance.decidedBy)
            obj["resolutionProvenance"] = provenance.toJSON()
            obj["chatContinuation"] = .object(["lifeID": .string(lifeID)])
            if let record = ApprovalRecord(json: .object(obj)), !Self.hasChatReportingObligation(record) {
                obj["chatContinuation"] = .object([
                    "lifeID": .string(lifeID), "done": .bool(true), "settlement": .string("no_reporting")
                ])
            }
            mutated[idx] = .object(obj)
            guard let rec = ApprovalRecord(json: .object(obj)) else {
                throw ApprovalInboxError.malformedResponse("could not re-parse mutated record")
            }
            resolvedRecord = rec
            break
        }
        guard let final = resolvedRecord else {
            throw ApprovalInboxError.notFound(id)
        }
        try await DurableFiles.writeJSON(.array(mutated), to: approvalsPath)
        return final
      }
    }
    public func markRunning(_ id: String, running: Bool = true, at now: Date = Date()) async throws {
        try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] in
            var items = try Self.loadApprovalRowsChecked(at: approvalsPath)
            guard let index = items.firstIndex(where: { $0.objectValue?["id"] == .string(id) }),
                  case .object(var object) = items[index], object["executedAction"] == nil else { return }
            object["running_since"] = running ? .string(NativeTimestampFormat.fractionalUTCOffset(now)) : nil
            items[index] = .object(object)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
        }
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
            var mutated = checked.rows
            var annotated: ApprovalRecord?
            for (index, item) in checked.rows.enumerated() {
                guard case .object(var object) = item,
                      object["id"] == .string(id) else { continue }
                if onlyIfMissing {
                    let current = try Self.readRecord(checked.records[index], lifeID: DataRootLife.current(in: root))
                    if current.executedAction != nil { return (current, false) }
                }
                object["executedAction"] = executedAction
                object["detail"] = .string(detail)
                object["running_since"] = nil
                guard let record = ApprovalRecord(json: .object(object)) else {
                    throw ApprovalInboxError.malformedResponse(
                        "could not re-parse annotated approval record"
                    )
                }
                if await ApprovalLifecycleBus.shared.awaitsHostReply(record) {
                    var state: [String: JSONValue] = if case .object(let saved)? = object["chatContinuation"] { saved } else { [:] }
                    state["done"] = .bool(true)
                    state["settlement"] = .string("host_reply")
                    object["chatContinuation"] = .object(state)
                }
                mutated[index] = .object(object)
                annotated = ApprovalRecord(json: .object(object))
                break
            }
            guard let annotated else { throw ApprovalInboxError.notFound(id) }
            try await DurableFiles.writeJSON(.array(mutated), to: approvalsPath)
            return (annotated, true)
        }
        guard written else { return record }
        guard let settled = try readContinuations([record]).first else {
            throw ApprovalInboxError.malformedResponse("approval \(record.id) has no execution continuation")
        }
        await recordProjection(settled).value
        await ApprovalLifecycleBus.shared.publish(.init(phase: .executed, record: settled,
            result: result ?? executedAction))
        return settled
    }
    public nonisolated static func defaultDataRoot() -> URL {
        PersistenceCore.defaultDataRoot()
    }
}
