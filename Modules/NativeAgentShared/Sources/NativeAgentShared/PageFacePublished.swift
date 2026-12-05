import Foundation
// Blueprint: | `PageFacePublished.swift` | Notification carrying the published page identity |

public struct PageFacePublished: NotificationCenter.AsyncMessage {
    public typealias Subject = NSString
    public let page: String
    public init(page: String) { self.page = page }

    public static func makeMessage(_ notification: Notification) -> Self? {
        (notification.object as? String).map(Self.init(page:))
    }
}
