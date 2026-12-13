// Blueprint: | `SessionSearchFace.swift` | Conversation search results and reading state |

public struct SessionSearchFace: FaceValue {
    public let query: String
    public let sections: SessionListFace
    public init(query: String, sections: SessionListFace) { self.query = query; self.sections = sections }
}
