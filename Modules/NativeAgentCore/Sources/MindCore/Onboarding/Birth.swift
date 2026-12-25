import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `Birth.swift` | `Birth`: the first line of the agent's life, written once as setup commits, and the names its hello goes by |

public enum Birth {
    public static let subject = "birth"
    public static let helloSubject = "birth:hello"

    static func record(_ manifest: OnboardingClient.OnboardingTransactionManifest, dataRoot: URL) async throws {
        try await Attention.postChecked(Happening(.moment, subject: subject, door: subject, who: "self",
            words: "I was born on this Mac. \(manifest.userName) set me up and named me \(manifest.agentName).",
            once: subject + ":" + manifest.transactionID, settled: true), dataRoot: dataRoot)
    }

    package static func latest(dataRoot: URL) async throws -> Experience? {
        try await ExperienceStore.at(dataRoot).committedHappenings(matching: [(kind: .moment, subject: subject, since: "")]).last
    }
}
