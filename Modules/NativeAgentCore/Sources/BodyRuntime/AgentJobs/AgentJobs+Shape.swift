import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `AgentJobs+Shape.swift` | A line shaped at birth: who it is (its instructions or a saved helper), the mind it thinks with, the conversation it is born knowing and the shape of its answer, read back from its report. |

extension AgentJobs {
    static let lineOnly = ["instructions", "as", "provider", "model", "effort", "from", "result"]

    struct Shape {
        var instructions: String?
        var helper: AgentJob.Helper?
        var choice: ProviderTurnChoice?
        var from: AgentJob.Birth?
        var result: JSONValue?
    }

    struct ShapeRefusal: Error {
        let reason: String
        let detail: String
        let path: String
    }

    static func shape(_ input: [String: JSONValue], verified: String?, steered: Bool, dataRoot: URL) async throws(ShapeRefusal) -> Shape {
        func given(_ key: String) -> String? {
            input[key]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        var shape = Shape()
        switch input["instructions"] {
        case nil, .null?: break
        case .string(let text)?:
            let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !written.isEmpty, written.count <= briefLimit else {
                throw ShapeRefusal(reason: "invalid_args", detail: "instructions are who this line is, in your words, at most \(briefLimit) characters. Nothing was started.",
                    path: "instructions")
            }
            shape.instructions = written
        default:
            throw ShapeRefusal(reason: "invalid_args", detail: "instructions are text: who this line is. Nothing was started.", path: "instructions")
        }
        let pin = ["provider", "model", "effort"].filter { given($0) != nil }
        if let named = given("as") {
            if shape.instructions != nil {
                throw ShapeRefusal(reason: "conflicting_args", detail: """
                    as makes the line \(named), in the words saved for it; instructions would write someone else. Pass one of them. Nothing was started.
                    """, path: "instructions")
            }
            if let key = pin.first {
                throw ShapeRefusal(reason: "conflicting_args", detail: """
                    \(named) thinks with its own saved model; \(key) would change it for this line. Change the helper with bot.update, or commission \
                    without as. Nothing was started.
                    """, path: key)
            }
            let definitions = BotDefinitionStore(dataRoot: dataRoot)
            let bot: BotDefinition
            do { bot = try definitions.get(botReference(named, definitions: definitions, dataRoot: dataRoot)) }
            catch { throw ShapeRefusal(reason: "unknown_helper", detail: error.localizedDescription + " Nothing was started.", path: "as") }
            guard bot.deleted != true else {
                throw ShapeRefusal(reason: "unknown_helper", detail: "\(bot.name) was deleted; bot.list names the helpers you have. Nothing was started.", path: "as")
            }
            do { shape.instructions = try BotChatContract.standingInstructions(for: bot) }
            catch { throw ShapeRefusal(reason: "unknown_helper", detail: "\(bot.name)'s words could not be read: \(error.localizedDescription) Nothing was started.", path: "as") }
            if bot.modelPinned == true {
                do { shape.choice = try await BotChatContract.choice(for: bot, dataRoot: dataRoot) }
                catch {
                    throw ShapeRefusal(reason: "model_unavailable", detail: """
                        \(bot.name)'s saved model cannot think now: \(error.localizedDescription) Change it with bot.update. Nothing was started.
                        """, path: "as")
                }
            }
            shape.helper = .init(id: bot.id, name: bot.name)
        } else if !pin.isEmpty {
            guard let model = given("model"), let effort = given("effort") else {
                throw ShapeRefusal(reason: "invalid_args", detail: """
                    model and effort pin the line's mind together; provider is needed only when more than one connected provider offers that \
                    model. bot.list with include_models true lists them. Omit all three and the line thinks as Chat does. Nothing was started.
                    """, path: given("model") == nil ? "model" : "effort")
            }
            let router = ProviderRouter(dataRoot: dataRoot)
            let provider: String
            if let named = given("provider") {
                provider = named
            } else {
                var offering: [String] = []
                do {
                    let connected = try await router.botModelChoices().objectValue?["providers"]?.arrayValue ?? []
                    for id in connected.compactMap({ $0.objectValue?["provider"]?.stringValue }) {
                        if try await router.botModelRefusal(provider: id, model: model, held: nil) == nil { offering.append(id) }
                    }
                } catch {
                    throw ShapeRefusal(reason: "model_unavailable", detail: "Providers could not be read: \(error.localizedDescription) Nothing was started.",
                        path: "model")
                }
                guard offering.count == 1 else {
                    throw ShapeRefusal(reason: offering.isEmpty ? "model_not_offered" : "conflicting_args", detail: offering.isEmpty
                        ? "No connected provider offers \(model); bot.list with include_models true lists what they offer. Nothing was started."
                        : "\(model) is offered by \(offering.joined(separator: ", ")); pass provider to say which. Nothing was started.",
                        path: offering.isEmpty ? "model" : "provider")
                }
                provider = offering[0]
            }
            let refusal: ProviderRouter.BotModelRefusal?
            do { refusal = try await router.botModelRefusal(provider: provider, model: model, held: nil) }
            catch { throw ShapeRefusal(reason: "model_unavailable", detail: "Providers could not be read: \(error.localizedDescription) Nothing was started.", path: "model") }
            if let refusal { throw ShapeRefusal(reason: refusal.code, detail: refusal.message + " Nothing was started.", path: refusal.field ?? "model") }
            if let problem = await router.botChoiceRejection(provider: provider, model: model, reasoningEffort: effort) {
                throw ShapeRefusal(reason: "model_unavailable", detail: problem + " Nothing was started.", path: "effort")
            }
            shape.choice = ProviderTurnChoice(provider: provider, model: model, reasoningEffort: effort, fast: false)
        }
        if let from = input["from"], from != .null {
            guard given("from")?.lowercased() == "here" else {
                throw ShapeRefusal(reason: "invalid_args", detail: "from takes \"here\": the conversation this call is made in. Nothing was started.", path: "from")
            }
            guard !steered else {
                throw ShapeRefusal(reason: "steered_turn", detail: """
                    Another agent's words reach this turn, so a line cannot start with this conversation; put what it needs in the brief. \
                    Nothing was started.
                    """, path: "from")
            }
            let kind: ChatThreadKind?
            do { kind = try SessionConversation.checkedKind(verified, dataRoot: dataRoot) }
            catch {
                throw ShapeRefusal(reason: "no_conversation", detail: "Your conversations could not be read: \(error.localizedDescription) Nothing was started.",
                    path: "from")
            }
            guard let session = verified, session != Attention.stream, let kind, kind != .ephemeral else {
                throw ShapeRefusal(reason: "no_conversation", detail: """
                    This turn is in no conversation a line can be born knowing; put what it needs in the brief and start it without from. Nothing was started.
                    """, path: "from")
            }
            let admitted: (boundary: String, withheld: [String])?
            do {
                let reader = SessionHistoryReader(dataRoot: dataRoot)
                admitted = try await reader.admittedPrefix(transcript: reader.transcriptBytes(forSessionId: session).bytes)
            } catch {
                throw ShapeRefusal(reason: "no_conversation", detail: "This conversation could not be read: \(error.localizedDescription) Nothing was started.", path: "from")
            }
            guard let admitted else {
                throw ShapeRefusal(reason: "no_conversation", detail: """
                    This conversation has nothing saved yet for a line to be born knowing; put what it needs in the brief. Nothing was started.
                    """, path: "from")
            }
            shape.from = .init(session: session, boundary: admitted.boundary, withheld: admitted.withheld)
        }
        if let result = input["result"], result != .null {
            guard let type = result.objectValue?["type"]?.stringValue, ["object", "array"].contains(type) else {
                throw ShapeRefusal(reason: "invalid_args", detail: """
                    result is a JSON schema whose type is object or array: the shape of the line's answer. Nothing was started.
                    """, path: "result")
            }
            if let problem = JSONValue.null.schemaProblem(schema: result), problem.keyword == "schema" {
                throw ShapeRefusal(reason: "invalid_args", detail: "result is not a JSON schema: \(problem.words). Nothing was started.", path: "result")
            }
            shape.result = result
        }
        return shape
    }

    static func answer(_ report: String, shape schema: JSONValue) -> (value: JSONValue?, problem: String?) {
        let bytes = Array(report.utf8)
        guard let end = bytes.lastIndex(where: { !" \t\r\n".utf8.contains($0) }), bytes[end] == UInt8(ascii: "}") || bytes[end] == UInt8(ascii: "]") else {
            return (nil, "The report does not end with a JSON object or array.")
        }
        let opener = bytes[end] == UInt8(ascii: "}") ? UInt8(ascii: "{") : UInt8(ascii: "[")
        var found: JSONValue?
        for start in stride(from: end, through: 0, by: -1) where bytes[start] == opener {
            if let value = try? JSONValue.parse(Data(bytes[start...end])) { found = value; break }
        }
        guard let value = found else { return (nil, "The report ends with no complete JSON object or array.") }
        if let problem = value.schemaProblem(schema: schema) { return (nil, problem.words) }
        guard let kept = try? value.serializedData(pretty: false), String(decoding: kept, as: UTF8.self).count <= reportLimit else {
            return (nil, "The value is past the \(reportLimit) characters kept inline; the report holds it whole.")
        }
        return (value, nil)
    }
}
