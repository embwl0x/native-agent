import NativeAgentCore
import Foundation
import Synchronization
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `SecurityCenter.swift` | Origin-aware checked decisions and retained audit evidence: every decision is kept, except that an allowed read with no effects, identical in everything but its id and time to one kept within the last hour, is not kept again. |

struct OriginAssessment: Sendable {
    var trusted: Bool
    var reason: String
    var isRemote: Bool
}

struct TelegramSecurityAllowlist: Sendable {
    var chatIds: Set<String>
    var userIds: Set<String>
    var surfaceLabel: String = "telegram"

    var isEmpty: Bool {
        chatIds.isEmpty && userIds.isEmpty
    }

    var count: Int {
        chatIds.union(userIds).count
    }

    func matches(chatId: String?, userId: String?) -> String? {
        if let chatId, chatIds.contains(chatId), let userId,
           userIds.contains(userId) || (surfaceLabel == "telegram" && chatId == userId) {
            return "\(surfaceLabel) chat allowlist matched"
        }
        if let userId, userIds.contains(userId) {
            return "\(surfaceLabel) user allowlist matched"
        }
        if surfaceLabel == "telegram", userId == nil, let chatId, userIds.contains(chatId) {
            return "telegram private user allowlist matched"
        }
        return nil
    }
}

public actor SecurityCenter {
    private struct AuditHistory: Sendable {
        var receipts: [SecurityReceiptSummary] = []
        var issues: [String] = []
    }

    public struct ConsentDidWrite: NotificationCenter.AsyncMessage {
        public typealias Subject = SecurityCenter
    }

    public nonisolated let dataRoot: URL
    let clock: @Sendable () -> Date
    let trustCenter: TrustCenter

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dataRoot = dataRoot
        self.clock = clock
        self.trustCenter = TrustCenter(
            dataRoot: dataRoot,
            clock: clock
        )
    }

    public func status(limit: Int = 8) async throws -> SecurityCenterStatus {
        let policy: Result<[String: JSONValue], any Error>
        do { policy = .success(try await trustCenter.loadTrustPolicyChecked()) }
        catch { policy = .failure(error) }
        return try await status(policy: policy, limit: limit)
    }

    public func status(policy checkedPolicy: Result<[String: JSONValue], any Error>, limit: Int = 8) async throws -> SecurityCenterStatus {
        let history: Result<AuditHistory, any Error>
        do {
            let details = try await ExperienceStore.at(dataRoot).details(.init(kinds: ["consent"], limit: limit, newestFirst: true))
            var reading = AuditHistory()
            for detail in details.reversed() {
                do {
                    let receipt = try Self.receiptSummary(JSONValue.parse(detail.row))
                    reading.receipts.append(receipt)
                } catch {
                    reading.issues.append("Consent detail \(detail.seq): \(error.localizedDescription)")
                }
            }
            history = .success(reading)
        }
        catch { history = .failure(error) }
        let recent: [SecurityReceiptSummary]
        switch history {
        case .success(let reading): recent = reading.receipts
        case .failure: recent = []
        }
        let policy: [String: JSONValue]
        do {
            policy = try checkedPolicy.get()
        } catch {
            return SecurityCenterStatus(
                status: "blocked",
                mode: "unavailable",
                developerMode: false,
                fullMac: false,
                killSwitchEnabled: true,
                trustedOrigins: 0,
                auditReceiptsPath: auditReceiptsPath.path,
                flags: [SecurityStatusFlag(
                    id: "trust_policy_unavailable",
                    title: "Trust Policy",
                    status: "blocked",
                    detail: "Saved authority state is unavailable: \(error.localizedDescription)",
                    enabled: false
                ), Self.auditFlag(enabled: nil, history: history)],
                recentReceipts: recent
            )
        }
        let security = JSONValue.objectOrEmpty(policy["securityPolicy"])
        let permission = policy["permissionLevel"]?.scalarText ?? "balanced"
        let developerMode = Self.bool(policy["developerMode"], default: false)
        let fullMac = Self.fullMacActive(policy: policy)
        let trustedOrigins = try await trustedOriginCount()
        let killSwitch = PermissionLaw.pauseEnabled(policy: policy)
        let signingRequired = Self.bool(security["signedRemoteCommandsRequired"], default: true)
        let trustedSigningWaiver = Self.bool(security["trustedRemoteHighRiskAllowed"], default: true)
        let audit = Self.auditFlag(enabled: Self.bool(security["auditReceiptsEnabled"], default: true), history: history)
        let flags = [
            SecurityStatusFlag(
                id: "security_center",
                title: "Kill Switch",
                status: killSwitch ? "blocked" : "off",
                detail: killSwitch ? "Everything is paused — I cannot take any action right now." : "Off, so nothing is paused.",
                enabled: true
            ),
            SecurityStatusFlag(
                id: "origin_trust",
                title: "Origin Trust",
                status: trustedOrigins > 0 ? "configured" : "limited",
                detail: trustedOrigins > 0 ? """
                    \(trustedOrigins) approved remote trust \(trustedOrigins == 1 ? "entry" : "entries") across Telegram, Slack, and paired phones. \
                    Each request still needs origin verification.
                    """ : "No approved remote trust entries. A remote request nobody verified can read; anything else it asks for waits for you.",
                enabled: true
            ),
            SecurityStatusFlag(
                id: "signed_remote_commands",
                title: "Signed Remote Commands",
                status: signingRequired ? "required" : "off",
                detail: (signingRequired
                    ? "An unsigned remote effect needs your approval unless its origin has a signature waiver. "
                    : "The signature requirement is off. Remote origin verification and ordinary permission checks still apply. ")
                    + (trustedSigningWaiver ? "Verified trusted origins have that waiver." : "Trusted origins have no signature waiver."),
                enabled: signingRequired
            ),
            audit,
        ]
        return SecurityCenterStatus(
            status: killSwitch ? "blocked" : ["failed", "partial"].contains(audit.status) ? "attention" : "configured",
            mode: permission,
            developerMode: developerMode,
            fullMac: fullMac,
            killSwitchEnabled: killSwitch,
            trustedOrigins: trustedOrigins,
            auditReceiptsPath: auditReceiptsPath.path,
            flags: flags,
            recentReceipts: recent
        )
    }

    private static func auditFlag(enabled: Bool?, history: Result<AuditHistory, any Error>) -> SecurityStatusFlag {
        var detail: String
        let status: String
        switch enabled {
        case nil:
            (status, detail) = ("unavailable", "The recording setting is unavailable because Trust policy could not be read.")
        case false?:
            (status, detail) = ("off", "Recording is off, so gated actions are not being logged.")
        case true?:
            switch history {
            case .failure: status = "failed"
            case .success(let reading): status = reading.issues.isEmpty ? "on" : "partial"
            }
            detail = "Recording is on."
        }
        switch history {
        case .failure(let error):
            detail += " Consent details could not be read: \(error.localizedDescription)"
        case .success(let reading):
            detail += " \(reading.receipts.count) \(reading.receipts.count == 1 ? "entry" : "entries") in the log so far."
            if !reading.issues.isEmpty { detail += " " + reading.issues.joined(separator: " ") }
        }
        return SecurityStatusFlag(id: "audit_receipts", title: "Security log", status: status, detail: detail, enabled: enabled == true)
    }

    public func evaluateTool(
        tool: String,
        input: [String: JSONValue],
        origin: SecurityOriginContext,
        enforceAutonomy: Bool = true,
        turn: Turn?
    ) async -> SecurityToolEnvelope {
        do {
            let snapshot = try await trustCenter.loadAuthorizationSnapshotChecked()
            let evaluatedAt = clock()
            return try await evaluateTool(
                tool: tool,
                input: input,
                origin: origin,
                enforceAutonomy: enforceAutonomy,
                snapshot: snapshot,
                evaluatedAt: evaluatedAt,
                turn: turn
            )
        } catch {
            return unavailablePolicyEnvelope(
                tool: tool,
                input: input,
                origin: origin,
                error: error,
                evaluatedAt: clock(),
                turn: turn
            )
        }
    }

    private func evaluateTool(
        tool: String,
        input: [String: JSONValue],
        origin: SecurityOriginContext,
        enforceAutonomy: Bool,
        snapshot: TrustPolicyAuthorizationSnapshot,
        evaluatedAt: Date,
        turn: Turn?
    ) async throws -> SecurityToolEnvelope {
        let batch: Bool = if tool == "app", case .array? = input["actions"] { true } else { false }
        if !batch, let reason = MacInjectionArgRedaction.unknownActionReason(in: .object(input)) {
            throw ToolFailureError(reason, effects: .none, owner: "the action catalog", code: "unknown_action",
                instruction: "Find the action by what it should do; a removed action's replacement is found the same way.", recovery: .correctArguments)
        }
        if let reason = MacInjectionArgRedaction.withheldArgumentReason(in: .object(input), includingUnknownActions: !batch) {
            if let correction = MacInjectionArgRedaction.argumentCorrectionReason(reason) {
                throw ToolFailureError(correction, effects: .none, code: "argument_contract_unavailable", recovery: .correctArguments)
            }
            throw ToolFailureError(reason, effects: .none, owner: "Action argument contract",
                code: "argument_contract_unavailable",
                instruction: """
                    Repair or identify the current action, then submit its original arguments again. Withheld arguments cannot be executed or \
                    approved.
                    """)
        }
        let policy = snapshot.policy
        let security = JSONValue.objectOrEmpty(policy["securityPolicy"])
        let canonicalTool = Self.policyToolName(tool)
        let trustedRoots = Self.trustedWorkspaceRoots(
            filePolicy: JSONValue.objectOrEmpty(policy["filePolicy"]),
            dataRoot: dataRoot
        )
        let profile = try Self.profile(
            tool: canonicalTool,
            input: input,
            dataRoot: dataRoot,
            turn: turn,
            trustedWorkspaceRoots: trustedRoots
        )
        let originAssessment = try await assessOrigin(origin, policy: policy, turn: turn)
        let fullMacYoloAuthority = Self.fullMacYoloAuthority(
            originAssessment: originAssessment,
            snapshot: snapshot
        )
        let (toolClass, autonomyLevel, autonomyReason, autonomyRemedy) = try PermissionLaw.answer(
            tool: tool, input: input, policy: policy, capabilities: profile.capabilities, turn: turn)
        let redacted = Self.redactValue(
            .object(MacInjectionArgRedaction.redacted(tool: canonicalTool, input: input, turn: turn))
        )
        let auditEnabled = Self.bool(security["auditReceiptsEnabled"], default: true)

        var decision = SecurityToolDecision.allow
        var reasons: [SecurityReason] = []
        reasons.append(.init(.autonomy, autonomyReason))
        var remedy = autonomyRemedy
        if !originAssessment.trusted {
            reasons.append(.init(.origin, originAssessment.reason))
        }

        if let paused = PermissionLaw.workRefusal(policy: policy, for: .toolCall(tool: tool, input: input, turn: turn)) {
            decision = .block
            reasons.append(.init(.cause, paused.detail))
            remedy = paused.remedy
        }

        if decision != .block {
            switch autonomyLevel {
            case .blocked:
                decision = .block
                reasons.append(.init(.cause, autonomyReason))
            case .confirm where enforceAutonomy:
                decision = .ask
                reasons.append(.init(.cause, autonomyReason))
            case .auto, .confirm:
                break
            }
        }

        let signatureMissing = !(originAssessment.trusted && Self.bool(security["trustedRemoteHighRiskAllowed"], default: true))
            && Self.bool(security["signedRemoteCommandsRequired"], default: true) && origin.commandSignatureVerified != true
        if decision != .block, originAssessment.isRemote, !originAssessment.trusted || signatureMissing, toolClass != .read,
           !PermissionLaw.personDecided(tool: tool, input: input, turn: turn), !PermissionLaw.voice(tool: tool, input: input, turn: turn) {
            decision = .ask
            reasons.append(.init(.cause, originAssessment.trusted
                ? "This remote request has no verified signature, so it needs the user."
                : "\(originAssessment.reason): this request is not authenticated, so it needs the user."))
        }

        let now = NativeTimestampFormat.fractionalZulu(evaluatedAt)
        return SecurityToolEnvelope(
            id: UUID().uuidString,
            createdAt: now,
            tool: canonicalTool,
            surface: origin.surface,
            origin: origin,
            originTrusted: originAssessment.trusted,
            originTrustReason: originAssessment.reason,
            capabilities: profile.capabilities,
            risk: profile.risk.rawValue,
            autonomyLevel: autonomyLevel,
            fullMacYoloAuthority: fullMacYoloAuthority.state,
            decision: decision,
            allowed: decision == .allow,
            requiresApproval: decision == .ask,
            reasons: reasons,
            redactedInputPreview: redacted,
            auditReceiptsEnabled: auditEnabled,
            autonomyReason: autonomyReason,
            remedy: remedy
        )
    }

    private func unavailablePolicyEnvelope(
        tool: String,
        input: [String: JSONValue],
        origin: SecurityOriginContext,
        error: any Error,
        evaluatedAt: Date,
        turn: Turn?
    ) -> SecurityToolEnvelope {
        let canonicalTool = Self.policyToolName(tool)
        let failure = error as? ToolFailureError
        let cancelled = error is CancellationError
        return SecurityToolEnvelope(
            id: UUID().uuidString,
            createdAt: NativeTimestampFormat.fractionalZulu(evaluatedAt),
            tool: canonicalTool,
            surface: origin.surface,
            origin: origin,
            originTrusted: false,
            originTrustReason: "admission evidence is unavailable",
            capabilities: [],
            risk: CanonicalToolRisk.unavailable.rawValue,
            autonomyLevel: .blocked,
            fullMacYoloAuthority: .unavailable,
            decision: .block,
            allowed: false,
            requiresApproval: false,
            reasons: [.init(.cause, failure?.code == "unknown_action" ? error.localizedDescription
                : cancelled ? "\(canonicalTool) was cancelled before it was authorized. Nothing ran."
                : "\(canonicalTool) could not be authorized: \(error.localizedDescription)")],
            redactedInputPreview: Self.redactValue(
                .object(MacInjectionArgRedaction.redacted(tool: canonicalTool, input: input, turn: turn))
            ),
            auditReceiptsEnabled: true,
            remedy: failure?.recovery == .correctArguments ? failure?.remedy()
                : Repair.remedy(owner: failure?.owner ?? (cancelled ? canonicalTool : "trust/policy.json"), nextCall: nil,
                tap: failure?.tap,
                instruction: failure?.instruction ?? (cancelled ? "Call it again. No policy needs repair."
                    : "Preserve the unavailable source and repair the reported cause before retrying."))
        )
    }

    private static let standingReads = Mutex<[Data: Date]>([:])
    private static let standingReadRestated: TimeInterval = 3_600

    public func record(_ envelope: SecurityToolEnvelope) async throws {
        guard envelope.auditReceiptsEnabled else { return }
        guard let at = NativeTimestampFormat.parseISO8601(envelope.createdAt) else {
            throw PersistenceCoreError.ioFailure("Consent decision \(envelope.id) has an unreadable created_at timestamp")
        }
        var reserved: Data?
        if envelope.allowed, !envelope.requiresApproval, !envelope.hasSideEffects {
            var same = envelope
            same.id = ""
            same.createdAt = ""
            let decision = Data(dataRoot.path.utf8) + (try same.toJSONValue().serializedData(pretty: false))
            let restated = Self.standingReadRestated
            let standing = Self.standingReads.withLock { reads in
                if let kept = reads[decision], at.timeIntervalSince(kept) < restated { return true }
                if reads.count >= 512 { reads = reads.filter { at.timeIntervalSince($0.value) < restated } }
                reads[decision] = at
                return false
            }
            if standing { return }
            reserved = decision
        }
        do {
            try await ExperienceStore.at(dataRoot).note([
                .init(source: "trust", at: at, subject: "", kind: "consent", row: try envelope.toJSONValue().serializedData(pretty: false))
            ], durable: true)
        } catch {
            if let reserved { Self.standingReads.withLock { reads in if reads[reserved] == at { reads[reserved] = nil } } }
            throw error
        }
        NotificationCenter.default.post(ConsentDidWrite())
    }

    private var auditReceiptsPath: URL {
        dataRoot.appendingPathComponent("experiences/experiences.sqlite")
    }

    func assessOrigin(
        _ origin: SecurityOriginContext,
        policy: [String: JSONValue],
        turn: Turn?
    ) async throws -> OriginAssessment {
        let surfaceProfile = ConversationSurfaceProfile(origin.surface)
        let surface = surfaceProfile.id
        let remote = surfaceProfile.isRemote || (origin.isRemote == true)
        if !remote {
            return OriginAssessment(trusted: true, reason: "local app surface", isRemote: false)
        }
        if PeerTurnEffectPolicy.isPeerBridge(surface: origin.surface), CapabilityLifecycle.turnWriteCheck(turn)() == nil {
            return OriginAssessment(trusted: true, reason: "a peer the user trusts or a command the user answered", isRemote: true)
        }
        if surface == "telegram" || surface == "slack" {
            let allowed = try await (surface == "telegram" ? telegramSecurityAllowlist() : slackSecurityAllowlist())
            if let reason = allowed.matches(chatId: origin.chatId, userId: origin.userId) {
                return OriginAssessment(trusted: true, reason: reason, isRemote: true)
            }
            if let unverified = Self.unverifiedRemoteIdentityAssessment(origin, surface: surface == "telegram" ? "Telegram" : "Slack") {
                return unverified
            }
            if let chatId = origin.chatId, allowed.chatIds.contains(chatId), origin.userId != nil {
                return OriginAssessment(trusted: false, reason: "\(surface) chat is allowlisted; this sender is not", isRemote: true)
            }
            if allowed.isEmpty {
                return OriginAssessment(trusted: false, reason: "\(surface) allowlist not configured for security proof", isRemote: true)
            }
            return OriginAssessment(trusted: false, reason: "\(surface) origin is not in allowlist", isRemote: true)
        }
        if surfaceProfile.isIOSRemote {
            let macControl = JSONValue.objectOrEmpty(policy["macControlPolicy"])
            let signedFullMac = Self.fullMacActive(policy: policy)
                && origin.commandSignatureVerified == true
            let pairedAllowed = origin.commandSignatureVerified == true && (signedFullMac
                || Self.bool(macControl[MacControlPolicyWireSnapshot.CodingKeys.remoteFromIosAllowed.rawValue], default: false))
            return OriginAssessment(
                trusted: pairedAllowed,
                reason: pairedAllowed ? "paired iOS remote control enabled" : "iOS remote control not trusted for high-risk actions",
                isRemote: true
            )
        }
        if let unverified = Self.unverifiedRemoteIdentityAssessment(
            origin,
            surface: surfaceProfile.id
        ) {
            return unverified
        }
        return OriginAssessment(trusted: false, reason: "remote origin has no trust root", isRemote: true)
    }

    static func unverifiedRemoteIdentityAssessment(
        _ origin: SecurityOriginContext,
        surface: String
    ) -> OriginAssessment? {
        func bound(_ value: String?) -> Bool {
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !bound(origin.chatId), !bound(origin.userId) else { return nil }
        return OriginAssessment(
            trusted: false,
            reason: "\(surface) turn arrived with no verified chat or user identity — "
                + "its transport bound none, so there is nothing to check against the "
                + "allowlist. Treating it as untrusted.",
            isRemote: true
        )
    }

    private func trustedOriginCount() async throws -> Int {
        let telegram = try await telegramSecurityAllowlist()
        let slack = try await slackSecurityAllowlist()
        let phones = try PairedPhoneAuthority.pairedCountChecked(
            at: dataRoot.appendingPathComponent("paired_phones.json")
        )
        return telegram.count + slack.chatIds.count + slack.userIds.count + phones
    }

    private func slackSecurityAllowlist() async throws -> TelegramSecurityAllowlist {
        let allowed = try TransportAllowlist.slack(dataRoot: dataRoot)
        return TelegramSecurityAllowlist(chatIds: allowed.chatIds, userIds: allowed.userIds, surfaceLabel: "slack")
    }

    public func remoteSenderIsAllowlisted(_ origin: SecurityOriginContext) async throws -> Bool {
        let surface = ConversationSurfaceProfile(origin.surface).id
        guard let allowed = try await (surface == "telegram" ? telegramSecurityAllowlist()
            : surface == "slack" ? slackSecurityAllowlist() : nil) else { return false }
        if let user = origin.userId { return allowed.userIds.contains(user) }
        return surface == "telegram" && origin.chatId.map(allowed.userIds.contains) == true
    }

    private func telegramSecurityAllowlist() async throws -> TelegramSecurityAllowlist {
        let allowed = try TransportAllowlist.telegram(dataRoot: dataRoot)
        return TelegramSecurityAllowlist(chatIds: allowed.chatIds, userIds: allowed.userIds)
    }
}
