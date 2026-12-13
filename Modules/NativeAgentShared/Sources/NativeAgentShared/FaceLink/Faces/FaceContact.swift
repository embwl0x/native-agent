import Foundation
// Blueprint: | `FaceContact.swift` | Contact identity, portrait and availability |

public struct FaceContact: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var portrait: Data?
    public var appBundleID: String?
    public var state: FaceReadState
    public var needsYou: Bool
    public init(id: String, label: String, portrait: Data?, appBundleID: String?, state: FaceReadState, needsYou: Bool) {
        self.id = id
        self.label = label
        self.portrait = portrait
        self.appBundleID = appBundleID
        self.state = state
        self.needsYou = needsYou
    }
}
