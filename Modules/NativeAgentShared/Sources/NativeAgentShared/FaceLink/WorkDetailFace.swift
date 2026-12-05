import Foundation
// Blueprint: | `WorkDetailFace.swift` | Work item detail, source and available commands |

public struct WorkDetailFace: FaceValue {
    public var kind: String
    public var id: String
    public var title: String?
    public var status: String?
    public var location: String?
    public var text: String?
    public var sourceDate: Date?
    public var state: FaceReadState
    public init(kind: String, id: String, title: String?, status: String?, location: String?, text: String?, sourceDate: Date?,
                state: FaceReadState) {
        self.kind = kind
        self.id = id
        self.title = title
        self.status = status
        self.location = location
        self.text = text
        self.sourceDate = sourceDate
        self.state = state
    }
}
