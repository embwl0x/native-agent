// Blueprint: | `ChromeActiveTab.swift` | Chrome active-tab evidence |

public struct ChromeActiveTab: Sendable, Equatable {
    public let windowId: Int
    public let tabId: Int
    public let title: String?
    public let url: String?
    public let audible: Bool
}
