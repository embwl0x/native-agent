import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindMemoryJudgment+Message.swift` | Bind a promise with the Desk reader as of the exchange in which it was made |

extension MindMemoryJudgment {
    public func bindPromise(_ promise: MemoryManagerPromise, to step: DeskStep, exchange: CognitiveMomentTurn,
                            store: DeskStore, turn: Turn) async throws -> DeskStep {
        let since = exchange.repliedAt ?? exchange.occurredAt ?? Date()
        let condition = promise.instant.map { MyQueue.When.at($0).stored } ?? promise.when
        let moment: DeskWaitReading.Moment
        do {
            moment = try await DeskWaitReading.moment([("when", .string(condition))], now: since, store: store, turn: turn, promise: exchange)
        } catch is DeskWaitReading.AlreadyArrived {
            return step
        } catch let issue as ToolFailureError where issue.code == "invalid_input" || issue.code == "wait_cannot_arrive" || issue.code == "ambiguous_contact" {
            moment = .init(when: .news(promise.when))
        }
        var when = moment.when
        switch when {
        case .at(let date) where date <= Date(): return step
        case .userWrites(let about) where about == "reply:this":
            guard AdaptiveMemoryPromoter.personSpoke(exchange), let run = exchange.runId?.trimmedNonEmpty else {
                throw FoundationModelsError.decodeFailed("No recorded user question identifies the message to answer.")
            }
            when = .userWrites(about: "reply:" + Experience.answer(run: run))
        case .afterCard(let card):
            if try await AgentScreen.queueCard(card, dataRoot: store.dataRoot) == nil { when = .news(promise.when) }
        default: break
        }
        var bound = step
        bound.when = when.stored
        bound.card = when.card
        bound.sourceTime = moment.source
        bound.rhythm = moment.rhythm
        bound.declaredWait = moment.wait
        bound.filedAt = NativeTimestampFormat.fractionalZulu(since)
        return bound
    }
}
