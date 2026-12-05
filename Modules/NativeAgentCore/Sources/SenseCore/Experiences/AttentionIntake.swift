import NativeAgentShared
// Blueprint: | `AttentionIntake.swift` | Port that receives written happenings and arrivals |

/// What takes a written happening into the agent's attention: the cognition runtime, installed at launch. A happening written before it is installed
/// waits in the record and is taken when it opens.
public protocol AttentionIntake: Sendable {
    func took(_ experience: Experience) async
    func arrived() async
}
