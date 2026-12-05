import NativeAgentShared
// Blueprint: | `AttentionStream.swift` | Deliver cognitive thoughts, returns and rest through the attention stream |

public protocol AttentionStream: Sendable {
    /// Open one thought attending these, returning when it settles. A thought that cannot open leaves what it carried owed.
    func think(_ attended: Attended) async
    func returnTo(_ session: String, _ happenings: [Experience]) async
    func rest(_ attended: Attended) async
}
