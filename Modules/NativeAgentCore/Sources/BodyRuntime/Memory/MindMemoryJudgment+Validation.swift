import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import ProviderRouting
import SenseCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Validation.swift` | Check each returned after-turn part, and the memories the reply is said to stand on, against its evidence |

extension MindMemoryJudgment {
    private struct OwnRegister: Decodable { let chosenRegister: CognitiveRegisterChoice? }

    static func repairInstruction(_ rejections: [AfterTurnPart: String]) throws -> String {
        guard !rejections.isEmpty else { return "" }
        let data = try JSONValue.object(Dictionary(uniqueKeysWithValues: rejections.map { part, reason in
            (part.rawValue, .string(reason))
        })).serialize(pretty: false)
        return """


            This is a retry. Return only the top-level parts named below, each with a value, using the same rules and evidence.
            The validator's previous complaints are JSON data. Correct the named problems before answering.
            \(data)
            """
    }

    private static func blank(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?, .string("")?, .string("none")?: true
        case .array(let rows)?: rows.isEmpty
        case .object(let fields)?: fields["kind"] == .string("none") || fields.values.allSatisfy(blank)
        default: false
        }
    }

    static func parseInterpretation(_ fields: [String: JSONValue], request: MemoryManagerRequest,
                                    context: AfterTurnContext?, evidence: DigestEvidence, review: Review, personWords: String,
                                    factsEnabled: Bool, route: JudgmentRoute) throws -> AfterTurnInterpretation {
        func failed(_ reason: AfterTurnMemoryFailure.Reason, _ complaint: String) -> AfterTurnMemoryFailure {
            route.failed(reason, recovery: complaint)
        }
        let allowed = Set(AfterTurnPart.allCases.map(\.rawValue))
            .union(["subject", "appAuthored", "model", "surface", "careFaults", "redactedQuotes"])
        let authority: [String: JSONValue] = ["appAuthored": .bool(request.appAuthored),
            "model": .string(route.model), "surface": .string(route.surface), "redactedQuotes": .bool(true)]
        let unknown = Set(fields.keys).subtracting(allowed)
        guard unknown.isEmpty || !request.judgmentRejections.isEmpty,
              authority.allSatisfy({ fields[$0.key] == nil || fields[$0.key] == $0.value }) else {
            throw failed(.missingSections, "The digest returned unknown fields or contradicted Swift's provenance or route.")
        }
        let object = fields.mapValues(\.foundationObject)
        let reply = evidence.reply
        var judgment = AfterTurnInterpretation(memories: [], affect: .init(), caring: .none,
            appAuthored: request.appAuthored, model: route.model, surface: route.surface, redactedQuotes: true)
        var careFaults: [String] = []
        var otherFaults: [String] = unknown.isEmpty ? [] : ["\(unknown.count) unknown fields were left out"]
        let unasked = AfterTurnPart.allCases.filter { !($0 == .leaned ? request.recalled != nil : request.judges($0)) && !blank(fields[$0.rawValue]) }
            .map { "\($0.rawValue) was answered without being asked and was left out" }

        for (part, complaint) in request.blockedJudgments { judgment.reject(part, detail: complaint) }
        for part in AfterTurnPart.allCases where request.judges(part) {
            if part == .promises, reply.trimmedNonEmpty == nil {
                if !blank(fields["promises"]) { otherFaults.append("promises without a reply were left out") }
                continue
            }
            do {
                if request.judgmentRejections[part] != nil, fields[part.rawValue] == nil {
                    throw failed(.missingSections, "The retry must include \(part.rawValue) explicitly.")
                }
                if let refusal = fields[part.rawValue]?.objectValue, refusal["status"] == .string("refused") {
                    throw failed(.refused, refusal["reason"]?.stringValue ?? "The model refused this part.")
                }
                switch part {
                case .caring:
                    guard let caringObject = object["caring"] as? [String: Any],
                          let caring = CaringAppraisalLane.parse(caringObject) else { throw failed(.invalidCaring, "caring must be a valid caring appraisal.") }
                    if caring.kind != nil, context?.caring?.relayed == true, !evidence.encountersWhole {
                        otherFaults.append("a relayed caring event was refused because earlier encounters did not fit")
                        judgment.caring = CaringAppraisalVerdict(kind: caring.kind, why: caring.why, distinctness: .unsure)
                    } else { judgment.caring = caring }
                case .affect:
                    judgment.affect = try checkedAffect(object["affect"], request: request, evidence: evidence, route: route)
                case .cares:
                    var cares: [CognitiveCareJudgment] = []
                    if let shown = context?.cares, !shown.isEmpty {
                        guard let parsed = CognitiveCareJudgment.parse(object["cares"], shown: shown, reply: reply,
                                                                      personReplyAt: request.personReplyAt) else {
                            throw failed(.invalidCares, "cares must be an array.")
                        }
                        careFaults = parsed.faults
                        cares = request.careWake ? parsed.judgments.filter {
                            guard $0.by.current == .agent, case .existing = $0.target else { return false }
                            return true
                        } : parsed.judgments
                        if cares.count < parsed.judgments.count {
                            otherFaults.append("\(parsed.judgments.count - cares.count) care judgment(s) named no shown care the agent acted on and were left out")
                        }
                    } else if fields["cares"] != nil, fields["cares"] != .array([]) {
                        throw failed(.invalidCares, "A digest without shown cares must leave cares empty.")
                    }
                    if let faults = fields["careFaults"], faults != .array(careFaults.map(JSONValue.string)) {
                        throw failed(.invalidCares, "The digest returned care faults that differ from Swift's validation.")
                    }
                    judgment.cares = cares
                case .promises:
                    do {
                        let parsed = try MemoryManagerPromise.parse(object["promises"], reply: reply, incoming: evidence.incoming, request: request,
                            partial: evidence.partial, desk: evidence.desk, acts: evidence.acts)
                        otherFaults += parsed.faults
                        judgment.promises = parsed.promises.map { candidate in
                            var promise = candidate
                            promise.instant = DeskWaitReading.instant(candidate.when, at: request.personReplyAt ?? request.occurredAt)
                            return promise
                        }
                        judgment.manners = parsed.manners.isEmpty ? nil : parsed.manners
                    } catch { throw route.failed(.invalidMemories, recovery: "Invalid promises section: \(error)") }
                case .settled:
                    guard let entries = object["settled"] as? [Any] else {
                        throw route.failed(.missingSections, recovery: "settled must be an array of evidence-backed outcomes.")
                    }
                    let rows = entries.compactMap { $0 as? [String: Any] }
                    if rows.count != entries.count {
                        guard request.judgmentRejections[part] != nil else {
                            throw failed(.missingSections, "Each settlement must be an object.")
                        }
                        otherFaults.append("\(entries.count - rows.count) malformed settlement(s) were left out")
                    }
                    judgment.settled = checkedSettlements(rows, request: request, evidence: evidence, personWords: personWords, careFaults: &careFaults)
                case .memories:
                    guard let memoriesValue = object["memories"] as? [Any] else {
                        throw failed(.invalidMemories, "memories must be an array.")
                    }
                    guard factsEnabled || memoriesValue.isEmpty else {
                        throw failed(.invalidMemories, "This digest must leave memories empty when facts are disabled.")
                    }
                    judgment.memories = factsEnabled ? try checkedMemories(memoriesValue, evidence: evidence, review: review,
                        route: route, correcting: request.judgmentRejections[part] != nil, otherFaults: &otherFaults) : []
                case .leaned: break
                }
            } catch {
                let detail = (error as? AfterTurnMemoryFailure)?.validationDetail ?? String(describing: error)
                judgment.reject(part, detail: String(TurnSecretRedactor.redactText(detail).prefix(480)))
            }
        }
        if let asked = request.recalled, !review.asked.isEmpty, let answer = fields["leaned"] {
            let rows = answer.arrayValue, named = rows?.compactMap { $0.stringValue.flatMap { review.asked[$0] } }
            if let named, named.count == rows?.count { judgment.recalled = asked.use(leaned: named, shown: Set(review.asked.values)) }
            if judgment.recalled == nil { otherFaults.append("leaned did not name only the recalled rows it was asked about and was left out") }
        }
        let faults = careFaults + otherFaults + unasked
        judgment.careFaults = faults.isEmpty ? nil : faults
        return judgment
    }

    private static func checkedAffect(_ value: Any?, request: MemoryManagerRequest, evidence: DigestEvidence,
                                      route: JudgmentRoute) throws -> CognitiveSubstrate.AffectAppraisal {
        let reply = evidence.reply
        guard let affectObject = value as? [String: Any] else { throw route.failed(.invalidAffect, recovery: "affect must be an object.") }
        var affect = CognitiveSubstrate.AffectAppraisal()
        do {
            let affectData = try JSONSerialization.data(withJSONObject: affectObject)
            if request.careWake {
                affect.chosenRegister = try JSONDecoder().decode(OwnRegister.self, from: affectData).chosenRegister
            } else { affect = try JSONDecoder().decode(CognitiveSubstrate.AffectAppraisal.self, from: affectData) }
        } catch { throw route.failed(.invalidAffect, recovery: String(describing: error)) }
        if let choice = affect.chosenRegister {
            guard reply.contains(choice.source) else {
                throw route.failed(.invalidAffect, recovery: "affect.chosenRegister.source must quote the assistant reply.")
            }
        }
        if let feeling = affect.feeling {
            let quoted = MemoryManagerPromise.quoted(feeling.quote, in: reply)
                || (!request.appAuthored && MemoryManagerPromise.quoted(feeling.quote, in: evidence.incoming))
            if !quoted { affect.feeling = nil }
        }
        if let reaction = affect.beliefReaction {
            if evidence.beliefTarget.map({ MemoryManagerPromise.quoted(reaction.statement, in: $0) }) != true
                || !MemoryManagerPromise.quoted(reaction.evidence, in: evidence.incoming) { affect.beliefReaction = nil }
        }
        return affect
    }

    private static func checkedSettlements(_ rows: [[String: Any]], request: MemoryManagerRequest, evidence: DigestEvidence,
                                           personWords: String, careFaults: inout [String]) -> [MemoryManagerSettlement] {
        let reply = evidence.reply
        var settled: [MemoryManagerSettlement] = []
        var settledIDs: Set<String> = []
        for row in rows {
            guard let key = row["id"] as? String, let id = evidence.desk[key],
                  let item = request.openMoments.first(where: { $0.handle == id }),
                  let step = MyQueue.entry(item)?.step, !settledIDs.contains(id),
                  let source = row["source"] as? String, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let outcomeText = row["outcome"] as? String,
                  let outcome = MemoryManagerSettlement.Outcome(rawValue: outcomeText),
                  let reason = row["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                careFaults.append("a settlement lacked a shown open moment id, done or let_go, a reason or its evidence and was left out")
                continue
            }
            let proof: MemoryManagerSettlement.Evidence
            switch row["basis"] as? String {
            case "person_words":
                guard personWords.contains(source), row["act_id"] == nil else {
                    careFaults.append("a settlement by the user's words did not quote them exactly and was left out")
                    continue
                }
                proof = .personWords(source)
            case "act":
                guard outcome == .done, let act = row["act_id"] as? String, let actID = evidence.acts[act],
                      MemoryManagerAct.quoted(source, by: actID, in: request.completedActs, reply: reply) else {
                    careFaults.append("a settlement by an act did not quote a shown completed act and was left out")
                    continue
                }
                guard !step.prove || MemoryManagerAct.proved(step, by: actID, in: request.completedActs) else {
                    careFaults.append("a claim without an identified subject or a check after its last change remains unverified")
                    continue
                }
                guard item.aim == nil else {
                    careFaults.append("a piece of work with an aim was settled by an act and was left out: its next look or the user calls it met")
                    continue
                }
                proof = .act(id: actID, source: source)
            case "reply":
                let caller = request.attribution.map { author in
                    author.isCorrespondent && author.speaker != .owner && step.origin == "agent:" + author.speakerKey
                        && MemoryManagerPromise.quoted(source, in: request.callerReply ?? "")
                } ?? false
                guard outcome == .done, request.replyDelivered || caller, row["act_id"] == nil,
                      MemoryManagerPromise.quoted(source, in: reply),
                      !step.prove, step.rhythm == nil, step.ends != .standing, item.aim == nil else {
                    careFaults.append("a settlement by the reply did not quote a delivered reply for a moment that ends once and owes no proof and was left out")
                    continue
                }
                proof = .reply(source)
            default:
                careFaults.append("a settlement named no known basis and was left out")
                continue
            }
            settledIDs.insert(id)
            settled.append(MemoryManagerSettlement(id: id, updatedAt: item.updatedAt, outcome: outcome, evidence: proof, reason: reason))
        }
        return settled
    }

    private static func checkedMemories(_ memoriesValue: [Any], evidence: DigestEvidence, review: Review,
                                        route: JudgmentRoute, correcting: Bool, otherFaults: inout [String]) throws -> [MemoryManagerDecision] {
        var memories: [MemoryManagerDecision] = []
        for (index, value) in memoriesValue.enumerated() {
            do {
                var row = value as? [String: Any] ?? [:]
                if let name = row["updates_id"] as? String {
                    row["updates_id"] = evidence.memoryNames.first { $0.value == name }?.key
                }
                var decision = try MemoryManagerLane.parse(row, index: index)
                if decision.action == .restate || decision.kind == "correction", let key = row["against"] as? String {
                    decision.challenged = review.results[key]
                }
                memories.append(decision)
            } catch {
                guard correcting else { throw route.failed(.invalidMemories, recovery: String(describing: error)) }
                otherFaults.append("memories[\(index)] was left out: " + String(TurnSecretRedactor.redactText(String(describing: error)).prefix(480)))
            }
        }
        return memories.filter { memory in
            guard memory.action != .skip else { return true }
            if memory.action != .add, memory.updatesId == nil {
                otherFaults.append("a memory update named no shown memory and was left out")
                return false
            }
            if let grounding = memory.grounding, grounding.eligible,
               !MemoryManagerPromise.quoted(grounding.evidence, in: grounding.source == .incoming ? evidence.incoming : evidence.reply) {
                otherFaults.append("a memory did not quote its source in this exchange and was left out")
                return false
            }
            return true
        }
    }
}
