import Foundation
// Blueprint: | `PersonaDocument.swift` | Shared finished personality document used by the editor and agent pages, with who wrote or took out each of its passages and when |

public struct PersonaDocSpec: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let title: String
    public let content: String
    public let updatedAt: String?
    public var passages: [Passage]?

    public struct Passage: Sendable, Equatable, Codable {
        public let name: String
        public let by: String
        public let at: String
        public let gone: Bool?

        public init(name: String, by: String, at: String, gone: Bool? = nil) {
            self.name = name; self.by = by; self.at = at; self.gone = gone
        }
    }

    public init(id: String, title: String, content: String, updatedAt: String?, passages: [Passage]? = nil) {
        self.id = id
        self.title = title
        self.content = content
        self.updatedAt = updatedAt
        self.passages = passages
    }
}

