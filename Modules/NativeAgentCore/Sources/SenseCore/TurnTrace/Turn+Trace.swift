import Foundation
import NativeAgentCore
// Blueprint: | `Turn+Trace.swift` | `Turn` parts TurnTrace owns: the reply row the surface already draws and a reader of the envelope's trace route |

private enum ReplyRowPart: TurnPart { static let unset: TurnTraceContext.ReplyRow? = nil }
private enum ReplyRouteReaderPart: TurnPart {
    static let unset: (@Sendable (Turn) -> (destinationId: String?, threadId: String?))? = nil
}

extension Turn {
    public var traceReplyRoute: (@Sendable (Turn) -> (destinationId: String?, threadId: String?))? {
        get { self[ReplyRouteReaderPart.self] }
        set { self[ReplyRouteReaderPart.self] = newValue }
    }

    public var replyRow: TurnTraceContext.ReplyRow? {
        get { self[ReplyRowPart.self] }
        set { self[ReplyRowPart.self] = newValue }
    }
}
