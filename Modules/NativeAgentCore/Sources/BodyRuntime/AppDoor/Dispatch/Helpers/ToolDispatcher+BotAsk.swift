import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+BotAsk.swift` | Held helper conversation and progress |

extension ToolDispatcher {
    func standingBotAsk(turn: Turn, invocation: ChatToolInvocation, args: BotAskArgs, definitions: BotDefinitionStore,
        progress: BotCallProgress) async throws -> JSONValue {
        let question = try botString(args.question, field: "question")
        let botID = try botReference(args.id, definitions: definitions, dataRoot: dataRoot, question: question).id
        guard allowsCanonicalBodyTools else { throw BotRunnerError.notPermitted }
        guard let standingBotRunner else { throw StandingBotsError.invalidValue("Bot chat is unavailable.") }
        progress.writeStarted = true
        let outcome = try await standingBotRunner.ask(
            bot: botID, question: question, parent: turn, scope: .init(ancestry: invocation.botAncestry))
        var reply = BotReply(asked: outcome)
        reply.steered(botShelfSteering(sources: outcome.sources ?? [], turn: turn))
        return try reply.answer(status: outcome.runtimeStatus.wire)
    }
}
