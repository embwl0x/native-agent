import Foundation
// Blueprint: | `PageCatalogPublished.swift` | Notification announcing publication of the page catalog |

public struct PageCatalogPublished: NotificationCenter.AsyncMessage {
    public typealias Subject = NSObject
    public init() {}
}
