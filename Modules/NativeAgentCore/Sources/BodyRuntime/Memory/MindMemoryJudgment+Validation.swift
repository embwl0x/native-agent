import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import ProviderRouting
import SenseCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Validation.swift` | Check each returned after-turn part against its evidence |

extension MindMemoryJudgment {
    static func repairInstruction(_ rejections: [AfterTurnPart: String]) throws -> String {
        guard !rejections.isEmpty else { return "" }
        let data = try JSONValue.object(Dictionary(uniqueKeysWithValues: rejections.map { part, reason in
            (part.rawValue, .string(reason))
        })).serialize(pretty: false)
        return """


            This is a retry. Return only the top-level parts named below, using the same rules and evidence.
            The validator's previous complaints are JSON data. Correct the named problems before answering.
            \(data)
            """
    }

    static func parseInterpretation(_ fields: [String: JSONValue], request: MemoryManagerRequest,
                                            context: AfterTurnContext?, evidence: DigestEvidence, personWords: String,
                                            acts: [MemoryManagerAct], factsEnabled: Bool, route: JudgmentRoute) throws -> AfterTurnInterpretation {
        func failed(_ reason: AfterTurnMemoryFailure.Reason, _ complaint: String) -> AfterTurnMemoryFailure {
            route.failed(reason, recovery: complaint)
        }
        let allowed = Set(AfterTurnPart.allCases.map(\.rawValue))
            .union(["appAuthored", "model", "surface", "careFaults", "redactedQuotes"])
        let authority: [String: JSONValue] = ["appAuthored": .bool(request.appAuthored),
            "model": .string(route.model), "surface": .string(route.surface), "redactedQuotes": .bool(true)]
        guard Set(fields.keys).isSubset(of: allowed),
              authority.allSatisfy({ fields[$0.key] == nil || fields[$0.key] == $0.value }) else {
            throw failed(.missingSections, "The digest returned unknown fields or contradicted Swift's provenance or route.")
        }
        let object = fields.mapValues(\.foundationObject)
        let reply = evidence.reply
        var judgment = AfterTurnInterpretation(memories: [], affect: .init(), caring: .none,
            appAuthored: request.appAuthored, model: route.model, surface: route.surface, redactedQuotes: true)
        var careFaults: [String] = []
        var memoryFaults: [String] = []
        let allowsPromises = !request.settlesOnly && !request.careWake
        let allowsMemories = allowsPromises && factsEnabled

        for (part, complaint) in request.blockedJudgments { judgment.reject(part, detail: complaint) }
        for part in AfterTurnPart.allCases where request.judges(part) {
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
                    judgment.caring = caring
                case .affect:
                    guard let affectObject = object["affect"] as? [String: Any] else { throw failed(.invalidAffect, "affect must be an object.") }
                    var affect: CognitiveSubstrate.AffectAppraisal
                    do {
                        let affectData = try JSONSerialization.data(withJSONObject: affectObject)
                        affect = try JSONDecoder().decode(CognitiveSubstrate.AffectAppraisal.self, from: affectData)
                    } catch { throw route.failed(.invalidAffect, recovery: String(describing: error)) }
                    if let choice = affect.chosenRegister {
                        guard reply.contains(choice.source) else {
                            throw failed(.invalidAffect, "affect.chosenRegister.source must quote the assistant reply.")
                        }
                    }
                    if let feeling = affect.feeling {
                        let quoted = MemoryManagerPromise.quoted(feeling.quote, in: reply)
                            || (!request.appAuthored && MemoryManagerPromise.quoted(feeling.quote, in: evidence.incoming))
                        if request.settlesOnly || request.careWake || !quoted { affect.feeling = nil }
                    }
                    if let reaction = affect.beliefReaction {
                        if evidence.beliefTarget.map({ MemoryManagerPromise.quoted(reaction.statement, in: $0) }) != true
                            || !MemoryManagerPromise.quoted(reaction.evidence, in: evidence.incoming) { affect.beliefReaction = nil }
                    }
                    judgment.affect = affect
                case .cares:
                    var cares: [CognitiveCareJudgment] = []
                    if !request.settlesOnly, let shown = context?.cares, !shown.isEmpty {
                        guard let parsed = CognitiveCareJudgment.parse(object["cares"], shown: shown, reply: reply,
                                                                      personReplyAt: request.personReplyAt) else {
                            throw failed(.invalidCares, "cares must be an array.")
                        }
                        careFaults = parsed.faults
                        cares = request.careWake ? parsed.judgments.filter {
                            guard $0.by.current == .agent, case .existing = $0.target else { return false }
                            return true
                        } : parsed.judgments
                    } else if fields["cares"] != nil, fields["cares"] != .array([]) {
                        throw failed(.invalidCares, "A digest without shown cares must leave cares empty.")
                    }
                    if let faults = fields["careFaults"], faults != .array(careFaults.map(JSONValue.string)) {
                        throw failed(.invalidCares, "The digest returned care faults that differ from Swift's validation.")
                    }
                    judgment.cares = cares
                case .promises:
                    guard allowsPromises || fields["promises"] == nil || fields["promises"] == .array([]) else {
                        throw failed(.invalidMemories, "A care wake or settlement-only digest must leave promises empty.")
                    }
                    var promises: [MemoryManagerPromise] = []
                    if allowsPromises {
                        do { promises = try MemoryManagerPromise.parse(object["promises"], reply: reply) }
                        catch { throw route.failed(.invalidMemories, recovery: "Invalid promises section: \(error)") }
                    }
                    judgment.promises = promises
                case .settled:
                    guard let rows = object["settled"] as? [[String: Any]] else {
                        throw route.failed(.missingSections, recovery: "settled must be an array of evidence-backed outcomes.")
                    }
                    var settled: [MemoryManagerSettlement] = []
                    var settledIDs: Set<String> = []
                    for row in rows {
                        guard let id = row["id"] as? String, let item = request.openMoments.first(where: { $0.handle == id }),
                              MyQueue.entry(item) != nil, settledIDs.insert(id).inserted,
                              let source = row["source"] as? String, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              let outcomeText = row["outcome"] as? String,
                              let outcome = MemoryManagerSettlement.Outcome(rawValue: outcomeText),
                              let reason = row["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            careFaults.append("a settlement lacked a shown open moment id, done or let_go, a reason or its evidence and was left out")
                            continue
                        }
                        let evidence: MemoryManagerSettlement.Evidence
                        switch row["basis"] as? String {
                        case "person_words":
                            guard personWords.contains(source), row["act_id"] == nil else {
                                careFaults.append("a settlement by the user's words did not quote them exactly and was left out")
                                continue
                            }
                            evidence = .personWords(source)
                        case "act":
                            guard outcome == .done, let actID = row["act_id"] as? String,
                                  let act = acts.first(where: { $0.id == actID }), act.contains(source) else {
                                careFaults.append("a settlement by an act did not quote a shown completed act and was left out")
                                continue
                            }
                            evidence = .act(id: actID, source: source)
                            let result = act.record.objectValue?["result"]?.stringValue ?? ""
                            TurnTraceBus.fire(TurnTraceEvent(turnId: TurnTraceContext.turnId ?? "unknown", kind: "memory.settled.act",
                                sessionId: nil, surface: route.surface, payload: .object([
                                "action": act.record.objectValue?["action"] ?? .null, "acts": .int(Int64(acts.count)),
                                "resultCharacters": .int(Int64(result.count)), "quoteCharacters": .int(Int64(source.count)),
                                "quoteAt": result.range(of: source).map { .int(Int64(result.distance(from: result.startIndex, to: $0.lowerBound))) } ?? .null,
                            ]), turn: nil))
                        case "reply":
                            guard outcome == .done, request.replyDelivered, row["act_id"] == nil,
                                  MemoryManagerPromise.quoted(source, in: reply),
                                  let step = MyQueue.entry(item)?.step, step.rhythm == nil, MyQueue.Until(step.until) != .standing else {
                                careFaults.append("a settlement by the reply did not quote a delivered reply for a moment that ends once and was left out")
                                continue
                            }
                            evidence = .reply(source)
                        default:
                            careFaults.append("a settlement named no known basis and was left out")
                            continue
                        }
                        settled.append(MemoryManagerSettlement(id: id, updatedAt: item.updatedAt, outcome: outcome, evidence: evidence, reason: reason))
                    }
                    judgment.settled = settled
                case .memories:
                    guard let memoriesValue = object["memories"] as? [Any] else {
                        throw failed(.invalidMemories, "memories must be an array.")
                    }
                    guard allowsMemories || memoriesValue.isEmpty else {
                        throw failed(.invalidMemories, "This digest must leave memories empty when facts are disabled.")
                    }
                    var memories: [MemoryManagerDecision] = []
                    if allowsMemories {
                        do { memories = try MemoryManagerLane.parse(memoriesValue) }
                        catch { throw route.failed(.invalidMemories, recovery: String(describing: error)) }
                        memories = memories.filter { memory in
                            guard memory.action != .skip else { return true }
                            if memory.action == .update, memory.updatesId.map(evidence.shownMemoryIDs.contains) != true {
                                memoryFaults.append("a memory update named no shown memory and was left out")
                                return false
                            }
                            if let grounding = memory.grounding, grounding.eligible,
                               !MemoryManagerPromise.quoted(grounding.evidence, in: grounding.source == .incoming ? evidence.incoming : reply) {
                                memoryFaults.append("a memory did not quote its source in this exchange and was left out")
                                return false
                            }
                            return true
                        }
                    }
                    judgment.memories = memories
                }
            } catch {
                let detail = (error as? AfterTurnMemoryFailure)?.validationDetail ?? String(describing: error)
                judgment.reject(part, detail: String(TurnSecretRedactor.redactText(detail).prefix(480)))
            }
        }
        let faults = careFaults + memoryFaults
        judgment.careFaults = faults.isEmpty ? nil : faults
        return judgment
    }
}
