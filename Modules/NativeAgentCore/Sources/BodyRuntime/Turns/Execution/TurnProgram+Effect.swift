import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnProgram+Effect.swift` | Admit step effects and bind each selection to its proposal and invocation |

extension TurnProgram {
    static func digest(_ value: JSONValue) throws(TurnPartStepError) -> String {
        do { return try value.serializedSHA256() }
        catch { throw .storageUnavailable(error) }
    }

    struct App {
        let identity: String
        let invocationID = UUID().uuidString
        let id: String
        let input: [String: JSONValue]?
        let proposal: (step: Int, index: Int)?
        let held: String?
        var authored: Bool { proposal == nil }

        func matches(_ current: TurnStem.Tally.Proposal?) -> Bool {
            guard let proposal else { return true }
            guard let current, current.step == proposal.step, current.calls.indices.contains(proposal.index) else { return false }
            return current.calls[proposal.index].id == id
        }
    }

    struct Queued {
        let effect: Effect
        let identity: String
        let step: Int
        let askID: String

        func start() -> [String: JSONValue] {
            var start: [String: JSONValue] = ["id": .string(identity), "step": .int(Int64(step))]
            if case .app(let app) = effect {
                start["startedAt"] = .string(NativeTimestampFormat.fractionalZulu(Date()))
                start["invocationID"] = .string(app.invocationID)
                start["held"] = app.held.map(JSONValue.string)
                if app.held == nil { start["transcript"] = .bool(false) }
                if let proposal = app.proposal {
                    start["round"] = .int(Int64(proposal.step))
                    start["index"] = .int(Int64(proposal.index))
                } else if let input = app.input {
                    start["call"] = .object(["id": .string(app.id), "tool": .string("app"), "input": .object(input)])
                }
            }
            return start
        }
    }

    struct Opening {
        let system: SystemPromptSegments
        let tools: [String]?
        var body: JSONValue?

        static func admit(_ effect: [String: JSONValue], opening: inout Opening?, answers: [String: JSONValue]) throws(TurnPartStepError) {
            let supported: Set<String> = opening == nil
                ? ["effect", "id", "purpose", "note", "system", "tools"]
                : ["effect", "id", "purpose", "note"]
            let unsupported = effect.keys.filter { !supported.contains($0) }.sorted()
            guard unsupported.isEmpty else {
                throw .programFault(code: "malformed", why: """
                    Its model.call has unsupported fields: \(unsupported.joined(separator: ", ")). The stem owns messages and streaming; system \
                    and tools belong only on the first call.
                    """)
            }
            guard opening == nil else { return }
            guard case .object(let named)? = effect["system"], case .string(let stable)? = named["stable"],
                  case .string(let dynamic)? = named["dynamic"] else {
                throw .programFault(code: "malformed", why: "Its first model.call names no system {stable, dynamic}.")
            }
            var tools: [String]?
            if let offered = effect["tools"] {
                guard case .array(let names) = offered,
                      names.allSatisfy({ if case .string = $0 { true } else { false } }) else {
                    throw .programFault(code: "malformed", why: "Its first model.call tools must be an array of names.")
                }
                tools = names.compactMap { if case .string(let name) = $0 { name } else { nil } }
            }
            opening = Opening(system: SystemPromptSegments(stable: stable, dynamic: dynamic), tools: tools)
            if let anchor = named["body_anchor"]?.stringValue, !anchor.isEmpty,
               let body = answers["body"]?.objectValue, let joint = body["changed"]?.stringValue,
               anchor.contains("(body:\(joint))"), let digest = body["digests"]?.objectValue?[joint] {
                opening?.body = .object(["anchor": .string(anchor), "joint": .string(joint), "digest": digest])
            }
        }
    }

    enum Effect {
        case model(purpose: String?, note: String?)
        case app(App)
        case stream(String)
        case end
        case after
        case notebook([String: JSONValue])

        var name: String {
            switch self {
            case .model: "model.call"
            case .app: "app"
            case .stream: "reply.stream"
            case .end: "reply.end"
            case .after: "after"
            case .notebook: "notebook"
            }
        }

        init(_ item: JSONValue, step: Int, place: Int, round: inout Round?,
             opening: inout Opening?, answers: [String: JSONValue]) throws(TurnPartStepError) {
            let fields = item.objectValue ?? [:]
            guard fields["held"] == nil else {
                throw .programFault(code: "malformed", why: "Only the nerve wrapper can hold a model round.")
            }
            switch fields["effect"] {
            case .string("model.call"):
                try Opening.admit(fields, opening: &opening, answers: answers)
                self = .model(purpose: fields["purpose"]?.stringValue, note: fields["note"]?.stringValue)
            case .string("reply.stream"):
                guard case .string(let text)? = fields["text"] else {
                    throw .programFault(code: "malformed", why: "Its reply.stream must supply text as a string.")
                }
                self = .stream(text)
            case .string("reply.end"): self = .end
            case .string("after"): self = .after
            case .string("notebook"):
                guard case .object(let settings)? = fields["set"] else {
                    throw .programFault(code: "malformed", why: "Its notebook effect names no {set: {…}}: the settings its weigh reads.")
                }
                self = .notebook(settings)
            case .string("app"):
                guard case .object(let call)? = fields["call"] else {
                    throw .programFault(code: "malformed", why: "Its app effect names no call.")
                }
                if call["tool"] != nil {
                    guard call["tool"] == .string("app"), case .object(let input)? = call["input"] else {
                        throw .programFault(code: "malformed", why: "Its own app call must be {tool: \"app\", input: {…}}.")
                    }
                    let digest = try TurnProgram.digest(.object(input))
                    let id = "own_\(step)_\(place)_" + String(digest.prefix(16))
                    self = .app(App(identity: "app:" + id, id: id, input: input, proposal: nil, held: nil))
                    return
                }
                guard var current = round else {
                    throw .programFault(code: "malformed", why: "Its app effect names a model call, but no model round is current.")
                }
                var position: Int?
                if case .string(let id)? = call["id"], !id.isEmpty { position = current.ids.firstIndex(of: id) }
                else if case .int(let at)? = call["index"] { position = Int(exactly: at) }
                guard let position, current.ids.indices.contains(position), current.used.insert(position).inserted else {
                    throw .programFault(code: "malformed", why: "Its app effect names a call the model did not ask for, or one already run.")
                }
                round = current
                self = .app(App(identity: TurnProgram.callIdentity(current, position), id: current.ids[position], input: nil,
                    proposal: (current.step, position), held: current.held[position]?.stringValue))
            default:
                throw .programFault(code: "malformed", why: "Its step returned an effect the stem does not run: \((try? item.serialize(pretty: false)) ?? "?").")
            }
        }
    }
}
