import Dispatch
import MacNerves
import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `TurnEngine+EpisodicContext.swift` | Person continuity, lived recall, private choices and recent acts with verified standalone bridge inspections kept out of conversation |

extension TurnEngine {
    typealias EpisodicContext = (life: String, working: String, acts: Set<String>, shown: [JSONValue], through: Date?)
    typealias EpisodicScope = (root: URL, sessionID: String)

    func episodicScope(_ sessionID: String?) throws -> EpisodicScope? {
        guard let root = remPinsDataRoot, let sessionID else { return nil }
        guard NativeAgentChatSessionID.isSafePathComponent(sessionID) else { throw CocoaError(.fileReadInvalidFileName) }
        return (root, sessionID)
    }

    func episodicContext(scope: EpisodicScope?, crossSessionRecall: Bool, now: Date,
                         turn: Turn, rehearsing: Bool) async throws -> EpisodicContext {
        guard let (root, sessionID) = scope else {
            return ("My recent life has no conversation boundary on this turn; no private choice was read.", "", [], [], nil)
        }
        let working: String, heldCharacters: Int?
        do {
            let held = try await ChatSessionScratch.workingMemory(dataRoot: root, sessionID: sessionID)
            heldCharacters = held?.count ?? 0
            working = held.map { "My private working memory for this conversation (not spoken):\n" + $0 } ?? ""
            if !rehearsing {
                RepairOwed.settle(root, operation: "context.working_memory:" + sessionID,
                    evidence: .init(source: "chat/sessions/\(sessionID)/scratch.json", id: sessionID))
            }
        } catch {
            if rehearsing || error is CancellationError { throw error }
            heldCharacters = nil
            working = Self.lifeUnavailable(error, root: root, owner: "chat/sessions/\(sessionID)/scratch.json",
                operation: "context.working_memory:" + sessionID)
                + " My held choice is unknown; this does not establish that I made no choice."
        }
        do {
            let life = try await recentLifeContext(root: root, sessionID: sessionID,
                crossSessionRecall: crossSessionRecall, now: now, heldCharacters: heldCharacters, turn: turn, rehearsing: rehearsing)
            if rehearsing { return (life.text, working, life.acts, [], nil) }
            RepairOwed.settle(root, operation: "context.episodic:" + sessionID,
                evidence: .init(source: "experiences/experiences.sqlite", id: turn.id))
            return (life.text, working, life.acts, life.shown, life.through)
        } catch {
            if rehearsing || error is CancellationError { throw error }
            let life = Self.lifeUnavailable(error, root: root, owner: "experiences/experiences.sqlite",
                operation: "context.episodic:" + sessionID) + " This says nothing about what I did."
            TurnTraceBus.fireFromContext(kind: "context.episodic", sessionId: sessionID,
                payload: .object(["status": .string("unavailable"), "cause": .string(error.localizedDescription)]), turn: turn)
            return (life, working, [], [], nil)
        }
    }

    private static func lifeUnavailable(_ error: Error, root: URL, owner: String, operation: String) -> String {
        let words = "My reading of \(owner) is unavailable: \(error.localizedDescription). Repair that source before treating it as read."
        RepairOwed.owe(root, id: UUID().uuidString, kind: .run, operation: operation, owner: owner, words: words)
        return words
    }

    static func personContinuityAllowed(root: URL, sessionID: String, turn: Turn) throws -> Bool {
        if let decided = turn[PersonContinuity.self] { return decided }
        return try elsewhereAudience(root: root, sessionID: sessionID, turn: turn) == .personContinuity
    }

    enum ElsewhereAudience { case restrictedPeer, personContinuity, neither }

    static func elsewhereAudience(root: URL, sessionID: String, turn: Turn) throws -> ElsewhereAudience {
        let principal = turn.originPrincipal
        let agent = principal.hasPrefix("agent:")
        if turn.hasUntrustedSteering(requiringTrustedCaller: agent) { return .restrictedPeer }
        if let decided = turn[PersonContinuity.self] { return decided ? .personContinuity : .neither }
        guard let envelope = turn.envelope else { return .neither }
        if agent { return .personContinuity }
        switch principal {
        case "person":
            if let origin = turn.origin {
                guard origin.authored != .agent, origin.agent == nil, ["chat", "ios"].contains(origin.surface) else { return .neither }
            }
            guard envelope.agent == nil else { return .neither }
            let user = ["chat", "ios"].contains(envelope.surface) || TurnRunner.isUsersTurn(
                surface: envelope.surface, sessionId: sessionID, dataRoot: root, turn: turn)
            return user ? .personContinuity : .neither
        case "self":
            if !turn.steeringStamp().isEmpty || sessionID == Attention.stream { return .personContinuity }
            guard let row = try SessionConversation.checkedRow(sessionID, dataRoot: root),
                  SessionConversation(rows: [row]).kind(sessionID)?.isPersonConversation == true,
                  let source = row["source"]?.stringValue else { return .neither }
            return ["app", "ios"].contains(source) ? .personContinuity : .neither
        default: return .neither
        }
    }

    static func livedRecallAllowed(root: URL, sessionID: String?, turn: Turn) throws -> Bool {
        guard let sessionID, !turn.originPrincipal.hasPrefix("agent:"), turn.workingHelper == nil,
              try !SessionConversation.checkedIsHelper(sessionID, dataRoot: root) else { return false }
        return try personContinuityAllowed(root: root, sessionID: sessionID, turn: turn)
    }

    static func peerContinuityTurn(_ turn: Turn) -> Bool {
        turn.untrustedSteering
    }

    private var lifeCandidates: Int { 24 }

    private func recentLifeContext(root: URL, sessionID: String,
                           crossSessionRecall: Bool, now: Date, heldCharacters: Int?, turn: Turn, rehearsing: Bool) async throws
        -> (text: String, acts: Set<String>, shown: [JSONValue], through: Date?) {
        let across = try crossSessionRecall && Self.personContinuityAllowed(root: root, sessionID: sessionID, turn: turn)
        let ownMind = sessionID == Attention.stream && turn.originPrincipal == "self" && !Self.peerContinuityTurn(turn)
        let standalone = across && (turn.originPrincipal == "person" || ownMind)
        let store = ExperienceStore.at(root)
        let started = DispatchTime.now().uptimeNanoseconds
        func elapsedMs() -> Int64 { Int64((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000) }
        let since = try await store.lastSpoken(in: sessionID, through: now, readOnly: rehearsing, forRecentActs: true)
        let sinceMs = elapsedMs()
        let recent = try await store.recentLife(after: since, through: now, limit: 96, readOnly: rehearsing)
        if rehearsing { return ("", [], [], nil) }
        let recentMs = elapsedMs()
        let acted = recent.filter { experience in
            guard let outcome = experience.outcome, !experience.cause.contains(where: turn[SessionStrand.Taken.self].contains) else { return false }
            return !(outcome.status == "ok" && outcome.effects == .some(.none))
        }
        let subjects = Array(Set(acted.prefix(lifeCandidates).flatMap(\.cause)))
        let trace = subjects.isEmpty ? nil : try await TurnTracePersistLane(dataRootOverride: root).events(
            .init(subjects: subjects, kinds: ["tool.dispatch"], from: since, through: now, limit: 192, newestFirst: true))
        var receipts: [String: TurnTraceEvent] = [:], children: [String: [String]] = [:]
        for event in trace?.events ?? [] {
            guard case .object(let payload) = event.payload, payload["phase"] == .string("end"),
                  case .object(let receipt)? = payload["receipt"], let id = receipt["id"]?.stringValue else { continue }
            receipts[id] = event
            if let parent = payload["parentId"]?.stringValue { children[parent, default: []].append(id) }
        }
        let byID = Dictionary(recent.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = [], ids: [String] = [], gaps: [String] = [], represented: Set<String> = [], unchanged: [String] = []
        var shown: [JSONValue] = []
        let delivered = turn[LifeDeliveredHere.self] ?? []
        let zone = TimeZone.current
        func local(_ date: Date) -> String {
            NativeTimestampFormat.localInstant(NativeTimestampFormat.plainZulu(date), in: zone)
        }
        for experience in acted.prefix(lifeCandidates) {
            try Task.checkCancellation()
            let event = receipts[experience.id]
            do {
                let scope = try await Self.lifeScope(experience, event: event, sessionID: sessionID,
                    includePersonActs: across, includeMindActs: ownMind, includeStandalone: standalone, store: store)
                guard scope.included else { continue }
                let disclose = scope.local || experience.kind != .act || AgentScreen.disclosesRecentLifeWords(experience)
                var standing: (words: String, represented: Set<String>)?
                do {
                    standing = try await Self.standingChanges(experience, children: children, recent: byID, receipts: receipts,
                        sessionID: sessionID, includePersonActs: across, includeMindActs: ownMind, includeStandalone: standalone, store: store)
                } catch {
                    if error is CancellationError { throw error }
                    gaps.append("what still stands inside " + experience.id + " is unreadable: " + error.localizedDescription)
                }
                let reading = await Self.lifeWords(experience, event: event, disclose: disclose, root: root, turn: turn,
                    standing: standing?.words)
                gaps += reading.gaps
                guard let words = reading.words else { continue }
                let digest = ConversationPrefixSeeding.componentFingerprint("life", [words])
                if delivered.contains(Self.lifeDelivery(id: experience.id, digest: digest)) {
                    unchanged.append(experience.id)
                    continue
                }
                represented.formUnion(standing?.represented ?? [])
                let stamp = NativeTimestampFormat.parseISO8601FractionalFirst(experience.updatedAt ?? experience.at).map(local)
                lines.append("- \(stamp ?? "time unavailable"): \(words)")
                ids.append(experience.id)
                shown.append(.object(["id": .string(experience.id), "digest": .string(digest)]))
                if lines.count == 4 { break }
            } catch {
                if error is CancellationError { throw error }
                gaps.append(error.localizedDescription)
            }
        }
        let heading = since.map { "My acts since \(local($0)), newest first:" }
            ?? "My newest recorded acts:"
        var parts = lines.isEmpty ? [] : [heading] + lines
        if recent.count == 96 {
            parts.append("This is the newest bounded slice of the record; earlier acts may remain outside it.")
        }
        if let unreadable = trace?.unreadable, unreadable > 0 { gaps.append("\(unreadable) receipt details could not be read") }
        if !gaps.isEmpty { parts.append("Some life evidence is unavailable: " + gaps.prefix(2).joined(separator: "; ")) }
        TurnTraceBus.fireFromContext(kind: "context.episodic", sessionId: sessionID, payload: .object([
            "since": since.map { .string(NativeTimestampFormat.fractionalZulu($0)) } ?? .null,
            "experience_ids": .array(ids.map(JSONValue.string)), "unchanged_ids": .array(unchanged.map(JSONValue.string)),
            "cross_conversation": .bool(across),
            "unavailable_count": .int(Int64(gaps.count)), "working_memory_characters": heldCharacters.map { .int(Int64($0)) } ?? .null,
            "since_ms": .int(sinceMs), "recent_ms": .int(recentMs), "total_ms": .int(elapsedMs())
        ]), turn: turn)
        return (parts.joined(separator: "\n"), Set(ids).union(represented), shown, gaps.isEmpty ? now : since)
    }

    static func lifeDelivered(in prior: [HistoryChatMessage], sessionID: String) -> Set<String> {
        var delivered: Set<String> = []
        for message in prior where message.role == "user" {
            guard let row = message.extras?.objectValue, row["sessionId"] == .string(sessionID) else { continue }
            for entry in SentTurnContext.lifeShown(in: row["metadata"]?.objectValue) {
                guard let id = entry.objectValue?["id"]?.stringValue, let digest = entry.objectValue?["digest"]?.stringValue else { continue }
                delivered.insert(lifeDelivery(id: id, digest: digest))
            }
        }
        return delivered
    }

    private static func lifeDelivery(id: String, digest: String) -> String { digest + " " + id }

    private static func bridgeInspection(_ act: Experience, event: TurnTraceEvent?) -> Bool {
        guard act.kind == .act, act.claims.isEmpty, act.owes.isEmpty, act.addressedTo.isEmpty,
              let outcome = act.outcome, let event, event.sessionId == nil, event.threadId == nil,
              event.destinationId?.isEmpty == false, act.cause == [event.turnId],
              act.evidence.contains(.init(source: "detail", id: act.id)),
              let fields = event.payload.objectValue, fields["parentId"] == nil,
              let receipt = fields["receipt"]?.objectValue, receipt["id"] == .string(act.id),
              receipt["action"] == .string(outcome.domain), receipt["status"] == .string(outcome.status),
              let result = receipt["resultReceipt"]?.objectValue else { return false }
        if outcome.effects == .some(.none) {
            return outcome.status == "failed" && receipt["resultClass"] == .string("refused") && result["effects"] == .string("none")
        }
        return outcome.status == "ok" && outcome.effects == nil && result["effects"] == nil && receipt["resultClass"] == .string("succeeded")
            && result["read_only"] == .bool(true) && AppActionBinding.declaredBinding(outcome.domain)?.read == true
    }

    static func lifeScope(_ experience: Experience, event: TurnTraceEvent?, sessionID: String,
                          includePersonActs: Bool, includeMindActs: Bool, includeStandalone: Bool, store: ExperienceStore) async throws
        -> (included: Bool, local: Bool) {
        var conversations: Set<String> = []
        if let source = event?.sessionId {
            if includePersonActs || includeMindActs && source == sessionID { return (true, source == sessionID) }
            guard source == sessionID else { return (false, false) }
            conversations.insert(source)
        }
        var forPerson = false
        enum Step { case enter(Experience), leave(String) }
        var pending: [Step] = [.enter(experience)], visiting: Set<String> = [], read: Set<String> = []
        while let step = pending.popLast() {
            try Task.checkCancellation()
            switch step {
            case .leave(let id):
                visiting.remove(id)
                read.insert(id)
            case .enter(let current):
                guard !visiting.contains(current.id) else {
                    throw ToolFailureError("A circular cause prevents reading experience \(experience.id).", effects: .none)
                }
                guard !read.contains(current.id) else { continue }
                visiting.insert(current.id)
                pending.append(.leave(current.id))
                forPerson = forPerson || current.addressedTo.contains(ForPerson.person)
                if includeStandalone, current.kind == .heard, current.evidence.contains(.init(source: "bridge.tool", id: current.id)),
                   !bridgeInspection(experience, event: event) { forPerson = true }
                for destination in current.addressedTo where destination.hasPrefix("conversation:") {
                    conversations.insert(String(destination.dropFirst("conversation:".count)))
                }
                for ref in current.evidence {
                    if ref.source.hasPrefix("chat/messages/") {
                        let name = String(ref.source.dropFirst("chat/messages/".count))
                        conversations.insert(name.hasSuffix(".jsonl") ? String(name.dropLast(".jsonl".count)) : name)
                    } else if ref.source == "conversation" { conversations.insert(ref.id) }
                }
                guard includePersonActs || conversations.allSatisfy({ $0 == sessionID }) else { return (false, false) }
                for cause in current.cause {
                    guard let parent = try await store.experience(cause) else {
                        if current.id == experience.id, event?.surface == AgentBridgeSurface.id,
                           bridgeInspection(experience, event: event) { continue }
                        throw ToolFailureError("The life record has not recorded cause \(cause).", effects: .none)
                    }
                    pending.append(.enter(parent))
                }
            }
        }
        let includesSession = conversations.contains(sessionID)
        return (includesSession || includePersonActs && (forPerson || !conversations.isEmpty), includesSession && conversations.count == 1)
    }

    private static func lifeWords(_ experience: Experience, event: TurnTraceEvent?, disclose: Bool, root: URL, turn: Turn,
                                  standing: String?) async -> (words: String?, gaps: [String]) {
        guard let outcome = experience.outcome else { return (nil, []) }
        guard outcome.domain != "chat.working_memory" else { return (nil, []) }
        let payload = event?.payload.objectValue
        let receipt = payload?["receipt"]?.objectValue
        if experience.kind == .act {
            if payload?["parentId"] != nil || receipt?["preview"] == .bool(true)
                || receipt?["resultClass"] == .string("preview") { return (nil, []) }
            let result = receipt?["resultReceipt"]?.objectValue
            let readOnly = AppActionBinding.declaredBinding(outcome.domain)?.read == true || result?["read_only"] == .bool(true)
            if readOnly, receipt?["resultClass"] == .string("succeeded"), outcome.effects != .occurred, outcome.effects != .unknown { return (nil, []) }
        }
        let effects = ([outcome.effects.map { "effects \($0.rawValue)" } ?? "effects unrecorded"] + [standing].compactMap { $0 }).joined(separator: "; ")
        guard disclose else { return ("\(lifeLine(outcome.domain)) — \(lifeLine(outcome.status)); \(effects)", []) }
        let action = receipt?["action"]?.trimmedString ?? outcome.domain
        let binding = AppActionBinding.declaredBinding(action)
        var target: String?
        var answer = receipt?["resultReceipt"].map(ToolResult.stepAnswer)
        var details: [String] = []
        var gaps: [String] = []
        if let authored = experience.face?.words, !authored.isEmpty { details.append(lifeLine(authored)) }
        if experience.kind == .act {
            if payload == nil || receipt == nil { gaps.append("closing dispatch evidence is unavailable in this read; inspect its recorded receipt") }
            if let raw = payload?["args"]?.stringValue, !raw.contains("…[+") {
                do {
                    let value = try JSONValue.parse(Data(raw.utf8))
                    guard let input = value.objectValue else { throw CocoaError(.fileReadCorruptFile) }
                    let args = input["args"]?.objectValue ?? input
                    let subjects = (binding?.subject ?? []).compactMap { args[$0]?.scalarText }.filter { !$0.isEmpty }
                    if !subjects.isEmpty { target = subjects.joined(separator: " / ") }
                    if let purpose = ["reason", "summary", "title", "note"].compactMap({ args[$0]?.stringValue }).first,
                       !purpose.isEmpty, purpose != target { details.append("intention: “" + lifeLine(purpose) + "”") }
                } catch { gaps.append("invocation wording is unreadable or shortened: " + lifeLine(error.localizedDescription)) }
            }
            if let raw = payload?["result"]?.stringValue {
                do {
                    let recorded = try JSONValue.parse(Data(raw.utf8))
                    if recorded.objectValue?["provider_projection"] == .string("bounded_tool_result") {
                        let reference = recorded.objectValue
                        if let bytes = reference?["original_bytes"], let handle = reference?["result_handle"]?.stringValue,
                           await ProviderToolResultRecoveryStore.shared.wholeBodyAvailable(handle: handle, dataRoot: root, turn: turn) {
                            details.append("whole result kept (\(try bytes.serialize(pretty: false)) bytes, [context.expand result:\(handle)])")
                        } else if let cut = reference?["retention_detail"]?.stringValue {
                            gaps.append(lifeLine(cut))
                        } else { gaps.append("the dispatch retains a bounded result reference, not the outcome wording; inspect the original receipt") }
                    } else { answer = ToolResult.stepAnswer(recorded) }
                } catch { gaps.append("receipt wording is unreadable: " + lifeLine(error.localizedDescription)) }
            } else { gaps.append("dispatch result wording is unavailable; inspect the original receipt") }
        } else if experience.face?.words.isEmpty != false {
            gaps.append("authored experience wording is unavailable; inspect its evidence")
        }
        target = lifeTarget(answer?.objectValue) ?? target
        if let detail = answer.flatMap(ChatToolOutcome.explanation), !details.contains(lifeLine(detail)) { details.append(lifeLine(detail)) }
        let subject = target.map { " on “" + lifeLine($0) + "”" } ?? ""
        let words = ([lifeLine(action) + subject + " — " + lifeLine(outcome.status), effects] + details).joined(separator: "; ")
        return (words, gaps)
    }

    private static let lifeTargetFields = ["target", "destination", "path", "cwd"]

    static func lifeTarget(_ fields: [String: JSONValue]?) -> String? {
        for key in lifeTargetFields {
            if let value = fields?[key]?.trimmedString { return value }
        }
        return nil
    }

    static func lifeLine(_ text: String) -> String {
        let line = TurnTraceRedactor.redactText(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(line.prefix(220)) + (line.count > 220 ? "…[shortened]" : "")
    }
}

package enum LifeDeliveredHere: NativeAgentCore.TurnPart { package static let unset: Set<String>? = nil }
package enum PersonContinuity: NativeAgentCore.TurnPart { package static let unset: Bool? = nil }
