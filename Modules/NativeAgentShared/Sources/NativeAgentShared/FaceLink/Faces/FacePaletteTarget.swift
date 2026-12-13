import Foundation
// Blueprint: | `FacePaletteTarget.swift` | Typed destination for a palette search result |

public enum FacePaletteTarget: Codable, Sendable, Equatable {
    case page(String)
    case tab(page: String, tab: String)
    case setting(page: String, tab: String?)
    case conversation(String, message: String? = nil)
    case newConversation
    case refresh(FaceRefreshScope)
    case desk(String)
    case memory(String)
    case dream(String)
    case helperResult(bot: UUID, entry: UUID)
}
