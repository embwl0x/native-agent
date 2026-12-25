import Foundation
// Blueprint: | `PresentationChoice.swift` | Optional window and Screen alternatives, their durable owners and the Face's pending answers |

public enum PresentationChoice: Codable, Hashable, Sendable {
    case follow(origin: String, landing: String)
    case screen

    public var scope: String {
        switch self {
        case .follow(let origin, _): "window:" + origin
        case .screen: "advanced:chat:work-closed:preview"
        }
    }

    public var key: String {
        let destination: String = switch self {
        case .follow(_, let landing): landing
        case .screen: "screen"
        }
        return SHA256Hex.of(utf8: "\(scope.utf8.count):\(scope)\(destination)")
    }

    public func owner(in replacements: [String: UUID]) -> UUID {
        Self.owner(of: key, in: replacements)
    }

    public static func owner(of key: String, in replacements: [String: UUID]) -> UUID {
        replacements[key] ?? StableHash.sha256UUID(utf8: key)
    }

    public static func isMemory(_ id: String) -> Bool {
        id.hasPrefix("hands-") && UUID(uuidString: String(id.dropFirst(6))) != nil
    }
}

public struct PresentationAnswer: Codable, Sendable {
    public let id: UUID
    public let choice: PresentationChoice
    public let owner: UUID
    public let tookBack: Bool

    public init(id: UUID, choice: PresentationChoice, owner: UUID, tookBack: Bool) {
        self.id = id
        self.choice = choice
        self.owner = owner
        self.tookBack = tookBack
    }

    public static func journal(in dataRoot: URL) -> URL { dataRoot.appendingPathComponent("presentation-pending.json") }

    public static func pending(at file: URL) throws -> [Self] {
        do { return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }
}
