import NativeAgentShared
// Blueprint: | `AttentionIntake.swift` | Port that receives written happenings and arrivals |

public protocol AttentionIntake: Sendable {
    func took(_ experience: Experience) async
    func enriched(_ experience: Experience) async
    func arrived() async
}
