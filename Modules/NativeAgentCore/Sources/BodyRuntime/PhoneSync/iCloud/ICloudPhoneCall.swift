import NativeAgentShared
// Blueprint: | `ICloudPhoneCall.swift` | Signed bridge message and admitted phone route identity. |

struct ICloudPhoneCall: Sendable {
    let msg: BridgeMessage
    let route: ICloudPhoneRoute
}
