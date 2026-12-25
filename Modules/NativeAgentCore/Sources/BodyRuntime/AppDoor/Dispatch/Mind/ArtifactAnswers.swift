import Foundation
import PersistenceCore
// Blueprint: | `ArtifactAnswers.swift` | A recorded file, image or link with the evidence for it, and the search that finds them |

struct RecordedArtifact: Codable, Sendable {
    struct Match: Codable, Sendable {
        let matchedTerms: [String]
        let missingTerms: [String]
        let filenameOrLabelTerms: [String]
        let topicCoverage: String
        let basis: String
    }

    let name: String
    let recordedLocator: String?
    var openCurrentFile: DoorRead?
    let source: String
    let recordedAt: String
    var sourceMessage: NearbyMessage?
    var conversationContext: [NearbyMessage]?
    var deskHandle: String?
    var deskTitle: String?
    var referenceID: String?
    var context: String?
    var readContext: DoorRead?
    var incomplete: Bool?
    var attachmentID: String?
    var recordedMime: String?
    var recordedType: String?
    var recordedVersion: String?
    var recordedSha256: String?
    var recordedDigest: String?
    var recordedByteSize: Int?
    let versionEvidence: String
    let approval: String
    var currentAvailability = "not_checked"
    let matching: Match
    var locatorNote: String?
    var availabilityNote: String?

    static func opener(_ path: String) -> DoorRead? {
        path.hasPrefix("/") && FileManager.default.fileExists(atPath: path) ? DoorRead(tool: "read_file", arguments: ["path": .string(path)]) : nil
    }

    mutating func locate(_ path: String) {
        openCurrentFile = Self.opener(path)
        if path.hasPrefix("/") { currentAvailability = openCurrentFile == nil ? "not_there" : "there" }
        else if !path.hasPrefix("http") {
            locatorNote = "Relative reference; original working directory is not established. Open its source context before resolving it."
        }
    }
}

struct ArtifactSearch: DoorAnswer {
    struct Coverage: Codable, Sendable {
        let completeInDeclaredScope: Bool
        let scope: String
        let sessionsScanned: Int
        let transcriptsScanned: Int
        let sessionOffset: Int
        let unavailableSessions: Int
        let malformedRows: Int
        let directoryListingFailed: Bool
        let deskAvailable: Bool
        let note: String
    }

    let artifacts: [RecordedArtifact]
    let matchedRecordCount: Int
    let moreMatchesInPage: Bool
    var nextSessionOffset: Int?
    let interpretation: String
    let coverage: Coverage
}

struct CurrentArtifacts: DoorAnswer {
    struct File: Codable, Sendable {
        var path: String
        let source: String
        var by: String?
        var agentID: String?
        var at: String?
        var modifiedAt: String?
        var isDirectory: Bool?
        var project: String?
        var name: String?
        var madeBy: String?
        var ref: String?
        var version: Int?
        var job: String?
        var messageID: String?
        var sessionID: String?
        var deskHandle: String?
        var untrustedRemoteData: Bool?
    }

    let files: [File]
    let total: Int
    let next: [String: JSONValue]?
    var thread: String?
    var session: String?
    var gaps: [String]?
    var unavailablePaths: Int?
    var interpretation = "Use path for mac.go name or files.read path, ref and version for reply.attach. By and at describe the source. Verify current bytes."
}
