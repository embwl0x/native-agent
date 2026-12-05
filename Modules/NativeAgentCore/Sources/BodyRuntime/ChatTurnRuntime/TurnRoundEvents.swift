import NativeAgentCore
// Blueprint: | `TurnRoundEvents.swift` | Order provider movement and readable arrivals in one stream |

struct TurnRoundEvents: Sendable {
    enum Event: Sendable {
        case provider(LLMMessageStreamEvent)
        case arrival(ChatTurnSteering.Offer)
    }
    let stream: AsyncThrowingStream<Event, Error>
    private let provider: Task<Void, Never>
    private let arrivals: Task<Void, Never>

    init(provider upstream: AsyncThrowingStream<LLMMessageStreamEvent, Error>, arrivals incoming: AsyncStream<ChatTurnSteering.Offer>) {
        let (stream, edge) = AsyncThrowingStream<Event, Error>.makeStream()
        self.stream = stream
        let provider = Task {
            do {
                for try await event in upstream {
                    try Task.checkCancellation()
                    edge.yield(.provider(event))
                }
                edge.finish()
            } catch { edge.finish(throwing: error) }
        }
        let arrivals = Task {
            for await offer in incoming {
                if Task.isCancelled { return }
                edge.yield(.arrival(offer))
            }
        }
        self.provider = provider; self.arrivals = arrivals
        edge.onTermination = { _ in provider.cancel(); arrivals.cancel() }
    }

    /// Cancelling only this round's forwarder closes its provider stream; the turn and its running calls are untouched.
    func cancel() { provider.cancel(); arrivals.cancel() }
}
