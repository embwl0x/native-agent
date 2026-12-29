import CoreGraphics
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Said.swift` | What the user said of a piece as they held it: a pointer to the message, with the version, the area and the moment they held; the words stay in the conversation, one copy |

extension MakeStudio {
    public struct Said: Codable, Sendable, Equatable {
        public let version: Int
        public let spot: InHand.Spot?
        public let conversation: String
        public let message: String
        public let at: String

        public init(version: Int, spot: InHand.Spot?, conversation: String, message: String, at: String) {
            self.version = version; self.spot = spot; self.conversation = conversation; self.message = message; self.at = at
        }

        public var place: String {
            let moment = spot?.at.flatMap { Int(exactly: $0.rounded(.down)) }.map { unsafe String(format: ", at %ld:%02ld", $0 / 60, $0 % 60) } ?? ""
            let copy: String
            switch spot?.rendition {
            case .smaller: copy = " (smaller phone copy)"
            case .chat: copy = " (chat copy)"
            case .unknown: copy = " (copy unknown)"
            default: copy = ""
            }
            let area = spot.map { $0.area == CGRect(x: 0, y: 0, width: 1, height: 1) ? "" : ", this area [\($0.words)]" } ?? ""
            return "On version \(version)" + copy + moment + area
        }
    }

    package func say(_ said: Said, of ref: String) throws {
        try CredentialFileLock.withLock(root) {
            guard var meta = try readMeta(ref), meta.made(said.version) != nil else { return }
            let stood = meta.said ?? []
            meta.said = stood.filter { $0.message != said.message || $0.conversation != said.conversation } + [said]
            if meta.said != stood { try write(meta) }
        }
    }
}
