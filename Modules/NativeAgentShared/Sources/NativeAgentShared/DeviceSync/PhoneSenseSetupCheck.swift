import Foundation
// Blueprint: | `PhoneSenseSetupCheck.swift` | One small fact on a phone message that goes anyway: when the phone last read its sense setup and found what it already told the Mac |

public struct PhoneSenseSetupCheck: Codable, Equatable, Sendable {
    public static let field = "senseSetupCheck"
    public let revision: String
    public let at: Date

    public init(revision: String, at: Date) {
        self.revision = revision
        self.at = at
    }

    public init?(metadata: [String: String]?) {
        guard let words = metadata?[Self.field]?.split(separator: " "), words.count == 2, let seconds = Double(words[1]),
              seconds.isFinite else { return nil }
        self.init(revision: String(words[0]), at: Date(timeIntervalSince1970: seconds))
    }

    public var metadata: [String: String] { [Self.field: "\(revision) \(Int(at.timeIntervalSince1970))"] }

    public static func revision(of setups: [PhoneSenseEvent]) -> String {
        SHA256Hex.of(utf8: setups.map(\.id).sorted().joined(separator: "\n"))
    }
}
