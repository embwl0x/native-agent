import NativeAgentCore
// Blueprint: | `ICloudPhoneRoute.swift` | Admitted signed phone route and exact reply destination. |

public struct ICloudPhoneRoute: Sendable, Equatable {
    let routeKey: String
    let replyTo: String
    let device: String?
    enum Sender: NativeAgentCore.TurnPart { static let unset: String? = nil }
    static let clientSurfaces: Set<String> = ["iphone"]

    struct Malformed: Error {
        let field: String
        let words: String
        let routeKey: String?
    }

    static func read(_ metadata: [String: String]?, device: String?) throws(Malformed) -> ICloudPhoneRoute {
        guard let routeKey = metadata?["routeKey"] else {
            throw Malformed(field: "routeKey", words: "The iPhone message has no routeKey, so no device can be answered.", routeKey: nil)
        }
        guard AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(routeKey) else {
            throw Malformed(field: "routeKey", words: """
                The iPhone message's routeKey "\(routeKey.prefix(80))" names no device (accepted: iphone, iphone:<device name>), so none can be \
                answered.
                """, routeKey: nil)
        }
        guard let surface = metadata?["clientSurface"], clientSurfaces.contains(surface) else {
            let given = metadata?["clientSurface"].map { "clientSurface \"\($0.prefix(40))\" is unknown" } ?? "clientSurface is missing"
            throw Malformed(field: "clientSurface", words: """
                iPhone message refused: its \(given) (accepted: \(clientSurfaces.sorted().joined(separator: ", "))). It wasn't started; update the \
                iPhone app and send it again.
                """, routeKey: routeKey)
        }
        return ICloudPhoneRoute(routeKey: routeKey, replyTo: surface, device: device)
    }
}
