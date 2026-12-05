import Foundation
import SenseCore
import NativeAgentCore
// Blueprint: | `MacFourVerbs+ScreenWatch.swift` | Open a watch from the exact window admitted by sight |

extension MacFourVerbs {
    /// Open only the sight’s exact window under its admission; nil hands remain read-only and authority is rechecked.
    public func watch(_ request: MacScreenWatch.Request, dataRoot: URL, hands: (@Sendable () async throws -> MacFourVerbs)?,
                      turn: Turn, context: MacOperationContext, authority: @escaping @Sendable () async throws -> Bool) async throws -> MacScreenWatch {
        let seen: Sighting
        switch await sight(part: nil, app: request.app, turn: turn, context: context) {
        case .blind(let reply):
            throw SenseFailure(code: Self.string(reply.detail["error"]) ?? "blind", message: reply.text, remedy: reply.detail["remedy"])
        case .seen(let sighting): seen = sighting
        }
        guard let pid = seen.pid, let frame = seen.windowFrame else {
            throw SenseFailure(code: "window_unavailable", message: "\(request.app) shows no window I can name to watch.")
        }
        return try await MacScreenWatch.start(app: seen.appName ?? request.app, dataRoot: dataRoot, pid: pid, window: frame, sighting: seen, request: request,
            verbs: hands, turn: turn, context: context, authority: authority)
    }
}
