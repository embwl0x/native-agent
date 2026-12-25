import NativeAgentShared
// Blueprint: | `TrustPolicy.swift` | Mac control policy received for the phone's Mac Tools page |

struct TrustPolicy: Decodable, Sendable {
    let macControlPolicy: MacControlPolicyWireSnapshot?
}
