import Foundation
import NativeAgentCore
// Blueprint: | `LLMMessageStreamEvent+Collection.swift` | Whole-reply collection and stream settlement |

extension LLMMessageStreamEvent {
    public static func reply(
        collecting events: @escaping @Sendable (LLMCall) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>,
        using recorder: LLMCallTraceRecorder, call: LLMCall
    ) async throws -> String {
        let work = ProviderReplyWork()
        var ownedCall = call
        ownedCall.replyWork = work
        let held = ownedCall
        return try await work.reply {
            if work.isStopped { throw CancellationError() }
            return try await collect(events(held), using: recorder, work: work, call: held)
        }
    }

    private static func collect(
        _ events: AsyncThrowingStream<LLMMessageStreamEvent, Error>,
        using recorder: LLMCallTraceRecorder,
        work: ProviderReplyWork, call: LLMCall
    ) async throws -> String {
        var text = ""
        var markers: [String] = []
        func output(trimmed: Bool = false) -> String {
            let prose = trimmed ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
            return ([prose] + markers).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        do {
            for try await event in events {
                switch event {
                case .textDelta(let delta): text += delta
                case .toolCall(let call):
                    let arguments = String(decoding: call.inputJSON, as: UTF8.self)
                    markers.append("<tool_use id=\"\(call.id)\" name=\"\(call.name)\">\(arguments)</tool_use>")
                case .toolBoundary(.outputLimit):
                    // A budget cut cannot authorize calls from this reply.
                    markers.removeAll()
                    throw LLMError.outputLengthLimit(partial: text)
                case .keepAlive, .callInput, .replyTextSettled, .toolBoundary: break
                }
            }
            await work.join()
            if work.isStopped { throw CancellationError() }
            return output(trimmed: true)
        } catch {
            // A decoding failure also joins live work. Never publish a terminal partial while its producer still runs.
            let stoppedByCaller = work.isStopped
            work.stop()
            await work.join()
            let failure: any Error = stoppedByCaller ? CancellationError() : error
            await recorder.recordPartialReply(output: output(), error: failure, call: call)
            throw failure
        }
    }
}
