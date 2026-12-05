import NativeAgentShared
// Blueprint: | `ICloudPhoneCall.swift` | Signed bridge message and admitted phone route identity. |

final class ICloudPhoneCall: Sendable {
    let msg: BridgeMessage
    let route: ICloudPhoneRoute
    let routeKey: String

    init(msg: BridgeMessage, route: ICloudPhoneRoute, routeKey: String) {
        self.msg = msg
        self.route = route
        self.routeKey = routeKey
    }
}
