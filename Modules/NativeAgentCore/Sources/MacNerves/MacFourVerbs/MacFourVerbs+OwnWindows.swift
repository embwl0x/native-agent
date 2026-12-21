// Blueprint: | `MacFourVerbs+OwnWindows.swift` | `MacFourVerbs`, `holdingActSerial`: an outermost act, named or by handle, runs under a bound driver and the act serial, and its reply names a window it closed and whose it was |
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore

extension MacFourVerbs {
    func holdingActSerial(sent: SentInput?, context: MacOperationContext,
                          _ work: @Sendable (MacOperationContext) async -> MacFourVerbsReply) async -> MacFourVerbsReply? {
        guard context.driver != nil else {
            let binding: MacDriverBinding
            do { binding = try await MacAttentionSessionStore.shared.bindDriver() }
            catch {
                let failure = SenseFailure(error)
                return .init(ok: false, text: failure.message, detail: [
                    "error": .string(failure.code), "effects": .string("none"), "remedy": failure.remedy ?? .null])
            }
            return await withTaskCancellationHandler {
                defer { binding.releaseHeldInputs() }
                return await context.holding(\.driver, binding) { context in
                    await holdingActSerial(sent: sent, context: context, work)
                }
            } onCancel: { binding.cancel() }
        }
        return await MacActSerial.shared.holding(context: context.with(\.sentInput, sent)) { context async throws(Never) -> MacFourVerbsReply in
            await MacActSerial.shared.ownInputs(context.driver)
            let before = MacOwnWindows.before(context: context)
            let worked = await work(context)
            let arrived = worked.detail[MacOwnWindows.arrivedKey]?.integerValue.flatMap(Int32.init(exactly:))
            let handed = MacFourVerbsReply(ok: worked.ok, text: worked.text, detail: worked.detail.filter { $0.key != MacOwnWindows.arrivedKey })
            return await MacOwnWindows.shared.settle(since: before, effects: self.effectObserverSource,
                activation: self.appActivationSource, arrived: arrived, context: context)
                .map { MacFourVerbsReply(ok: handed.ok, text: handed.text + "\n" + $0, detail: handed.detail) } ?? handed
        }
    }
}
