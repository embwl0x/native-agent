import ActivityKit
import AppIntents
import Foundation
// Blueprint: | `PhoneVoiceAttributes.swift` | The voice line's Live Activity carries the take and question, microphone start and operation offered there, never the spoken words |

struct PhoneVoiceAttributes: ActivityAttributes, Sendable {
    enum Operation: String, Codable, Sendable {
        case finish, stopVoice

        var label: String { self == .finish ? "Finish talking" : "Turn voice off" }
    }

    struct ContentState: Codable, Hashable, Sendable {
        let take: String?
        let operation: Operation?
        let liveSince: Date?
        let status: String
        var paused: Bool?

        static func opening(_ take: String) -> Self {
            Self(take: take, operation: .finish, liveSince: nil, status: "Opening the microphone")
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
