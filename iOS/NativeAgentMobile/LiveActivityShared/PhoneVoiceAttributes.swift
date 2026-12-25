import ActivityKit
import AppIntents
import Foundation
// Blueprint: | `PhoneVoiceAttributes.swift` | The voice line's Live Activity carries the current take, its microphone start and the operation offered for that take, never the spoken words |

struct PhoneVoiceAttributes: ActivityAttributes, Sendable {
    enum Operation: String, Codable, Sendable { case finish, stopVoice }

    struct ContentState: Codable, Hashable, Sendable {
        let take: String?
        let operation: Operation?
        let liveSince: Date?
        let status: String

        static func opening(_ take: String) -> Self {
            Self(take: take, operation: .finish, liveSince: nil, status: "Opening")
        }
    }
    let line: String
    let agentName: String
}

@MainActor
enum VoiceEnd {
    static var perform: (@MainActor (_ line: String, _ take: String, _ operation: PhoneVoiceAttributes.Operation) -> Void)?
}

struct VoiceEndIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Voice Line"
    static let isDiscoverable = false
    @Parameter(title: "Line") var line: String
    @Parameter(title: "Take") var take: String?
    @Parameter(title: "Operation") var operation: String?

    init() {}
    init(line: String, take: String, operation: PhoneVoiceAttributes.Operation) {
        self.line = line
        self.take = take
        self.operation = operation.rawValue
    }

    @MainActor func perform() async throws -> some IntentResult {
        if let take, let operation, let action = PhoneVoiceAttributes.Operation(rawValue: operation) {
            VoiceEnd.perform?(line, take, action)
        }
        return .result()
    }
}
