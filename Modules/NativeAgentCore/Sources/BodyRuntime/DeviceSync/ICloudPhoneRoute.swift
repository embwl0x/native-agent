import NativeAgentCore
// Blueprint: | `ICloudPhoneRoute.swift` | Admitted signed phone route and exact reply destination. |

public struct ICloudPhoneRoute: Sendable, Equatable {
    /// iphone or iphone:<device name>; every reply's targetSourceKey, so no other paired phone takes it.
    let routeKey: String
    let replyTo: String
    static let clientSurfaces: Set<String> = ["iphone"]
    static let repairOperation = "phone.chat.route"

    /// A field the phone always sends is missing or outside its set; `routeKey` is the device a refusal can still reach, nil when none can.
    struct Malformed: Error {
        let field: String
        let words: String
        let routeKey: String?
    }

    static func read(_ metadata: [String: String]?) throws(Malformed) -> ICloudPhoneRoute {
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
        return ICloudPhoneRoute(routeKey: routeKey, replyTo: surface)
    }
}
